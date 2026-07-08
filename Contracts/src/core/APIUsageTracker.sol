// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {ReentrancyGuardUpgradeable} from
    "@openzeppelin/contracts-upgradeable/utils/ReentrancyGuardUpgradeable.sol";

import {WORNOMOUSBase} from "./WORNOMOUSBase.sol";
import {ISubscriptionModule} from "../interfaces/ISubscriptionModule.sol";
import {IAPIUsageTracker} from "../interfaces/IAPIUsageTracker.sol";
import {SafeExecution} from "../libraries/SafeExecution.sol";

/// @title APIUsageTracker
/// @notice Real-time API usage tracking with per-second/minute rate limiting, burst protection,
///         and metered overage billing. Sits between the API gateway and the subscription system,
///         enforcing quotas and rate limits on every API call before it reaches the backend.
///
/// @dev Rate limiting model:
///      - Sliding window per-second and per-minute counters per subscriber
///      - Burst limit: configurable burst allowance within a sliding window
///      - Quota enforcement: checked against SubscriptionContract's included calls
///      - Overage detection: Enterprise plan calls beyond quota trigger metered billing
///
///      Integration: the off-chain API gateway calls `trackCall` before processing each request.
///      The tracker queries SubscriptionContract for quota status, enforces rate limits,
///      and records the call. Returns false if the call should be rejected.
contract APIUsageTracker is
    Initializable,
    WORNOMOUSBase,
    ReentrancyGuardUpgradeable,
    IAPIUsageTracker
{
    // ---------------------------------------------------------------------
    // Storage
    // ---------------------------------------------------------------------
    address public subscriptionContract;

    // Rate limit config (global, applies to all subscribers)
    RateLimitConfig public rateLimitConfig;

    // Per-subscriber rate tracking
    struct RateTracker {
        uint256 callsThisSecond;
        uint256 callsThisMinute;
        uint256 secondWindowStart;
        uint256 minuteWindowStart;
        // Burst tracking
        uint256 burstCalls;
        uint256 burstWindowStart;
    }

    mapping(address => RateTracker) private _rateTrackers;

    // Per-subscriber usage snapshots
    mapping(address => mapping(bytes32 => UsageSnapshot)) private _usageSnapshots;

    // Per-subscriber daily tracking
    mapping(address => uint256) private _dailyCallCount;
    mapping(address => uint256) private _dailyWindowStart;

    // Module-level tracking
    mapping(bytes32 => uint256) public moduleCallCount; // moduleId => total calls

    // Emergency pause
    bool private _paused;

    uint256[44] private __gap;

    // ---------------------------------------------------------------------
    // Modifiers
    // ---------------------------------------------------------------------
    modifier whenNotTrackerPaused() {
        if (_paused) revert SafeExecution.Unauthorized(msg.sender);
        _;
    }

    // ---------------------------------------------------------------------
    // Initializer
    // ---------------------------------------------------------------------
    constructor() {
        _disableInitializers();
    }

    function initialize(address accessControl_, address subscriptionContract_) external initializer {
        __WORNOMOUSBase_init(accessControl_);
        __ReentrancyGuard_init();

        if (subscriptionContract_ == address(0)) revert SafeExecution.ZeroAddress();
        subscriptionContract = subscriptionContract_;

        // Default rate limits: conservative starting point
        rateLimitConfig = RateLimitConfig({
            maxCallsPerSecond: 100,
            maxCallsPerMinute: 2000,
            burstLimit: 50,
            burstWindowSeconds: 10
        });
    }

    // ---------------------------------------------------------------------
    // Core tracking
    // ---------------------------------------------------------------------
    function trackCall(address subscriber, bytes32 subscriptionId, bytes32 moduleId)
        external
        nonReentrant
        returns (bool allowed)
    {
        // 0. Reject if tracker is paused
        if (_paused) {
            return false;
        }
        // 1. Check subscription is active
        ISubscriptionModule subModule = ISubscriptionModule(subscriptionContract);
        if (!subModule.isSubscriptionActive(subscriptionId)) {
            return false;
        }

        // 2. Check quota
        (bool hasQuota, uint256 remaining) = subModule.canMakeApiCall(subscriptionId);
        if (!hasQuota) {
            emit QuotaExhausted(subscriber, subscriptionId);
            return false;
        }

        // 3. Check rate limits
        if (_isRateLimited(subscriber)) {
            RateTracker storage rt = _rateTrackers[subscriber];
            emit RateLimitExceeded(
                subscriber,
                subscriptionId,
                rt.callsThisMinute,
                rateLimitConfig.maxCallsPerMinute
            );
            return false;
        }

        // 4. Record usage in subscription contract
        subModule.recordUsage(subscriptionId, 1, moduleId);

        // 5. Update rate trackers
        _updateRateTracker(subscriber);

        // 6. Update usage snapshot
        _updateUsageSnapshot(subscriber, subscriptionId);

        // 7. Track module-level stats
        moduleCallCount[moduleId]++;

        emit APICallTracked(subscriber, subscriptionId, moduleId);
        return true;
    }

    function trackCallBatch(
        address subscriber,
        bytes32 subscriptionId,
        uint256 callCount,
        bytes32 moduleId
    ) external nonReentrant returns (uint256 allowedCalls) {
        // Reject if tracker is paused
        if (_paused) {
            return 0;
        }
        // Check subscription
        ISubscriptionModule subModule = ISubscriptionModule(subscriptionContract);
        if (!subModule.isSubscriptionActive(subscriptionId)) {
            return 0;
        }

        // Check quota
        (bool hasQuota, uint256 remaining) = subModule.canMakeApiCall(subscriptionId);
        if (!hasQuota) {
            emit QuotaExhausted(subscriber, subscriptionId);
            return 0;
        }

        // Determine how many calls we can allow
        allowedCalls = callCount;
        if (remaining < callCount) {
            allowedCalls = remaining;
        }

        // Check rate limits - determine max we can send in current windows
        RateTracker storage rt = _rateTrackers[subscriber];
        _rollWindows(rt);

        uint256 secondBudget = rateLimitConfig.maxCallsPerSecond - rt.callsThisSecond;
        uint256 minuteBudget = rateLimitConfig.maxCallsPerMinute - rt.callsThisMinute;

        uint256 rateBudget = secondBudget < minuteBudget ? secondBudget : minuteBudget;

        // Burst limit check
        uint256 burstRemaining = 0;
        if (block.timestamp - rt.burstWindowStart <= rateLimitConfig.burstWindowSeconds) {
            if (rt.burstCalls < rateLimitConfig.burstLimit) {
                burstRemaining = rateLimitConfig.burstLimit - rt.burstCalls;
            }
        } else {
            burstRemaining = rateLimitConfig.burstLimit;
        }

        uint256 rateAllowed = rateBudget < burstRemaining ? rateBudget : burstRemaining;
        if (allowedCalls > rateAllowed) {
            allowedCalls = rateAllowed;
        }

        if (allowedCalls == 0) {
            emit RateLimitExceeded(subscriber, subscriptionId, rt.callsThisMinute, rateLimitConfig.maxCallsPerMinute);
            return 0;
        }

        // Record in subscription contract
        subModule.recordUsage(subscriptionId, allowedCalls, moduleId);

        // Update trackers
        rt.callsThisSecond += allowedCalls;
        rt.callsThisMinute += allowedCalls;
        rt.burstCalls += allowedCalls;

        // Update snapshot
        UsageSnapshot storage snap = _usageSnapshots[subscriber][subscriptionId];
        snap.callsThisCycle += allowedCalls;
        snap.callsToday += allowedCalls;
        snap.lastCallTimestamp = block.timestamp;

        // Track module stats
        moduleCallCount[moduleId] += allowedCalls;

        emit APICallTracked(subscriber, subscriptionId, moduleId);
        return allowedCalls;
    }

    function checkAllowance(address subscriber, bytes32 subscriptionId)
        external
        view
        returns (bool, uint256)
    {
        ISubscriptionModule subModule = ISubscriptionModule(subscriptionContract);

        if (!subModule.isSubscriptionActive(subscriptionId)) {
            return (false, 0);
        }

        (bool hasQuota, uint256 remaining) = subModule.canMakeApiCall(subscriptionId);
        if (!hasQuota) {
            return (false, 0);
        }

        // Also check rate limits
        RateTracker storage rt = _rateTrackers[subscriber];
        uint256 secondRemaining = rateLimitConfig.maxCallsPerSecond > rt.callsThisSecond
            ? rateLimitConfig.maxCallsPerSecond - rt.callsThisSecond
            : 0;
        uint256 minuteRemaining = rateLimitConfig.maxCallsPerMinute > rt.callsThisMinute
            ? rateLimitConfig.maxCallsPerMinute - rt.callsThisMinute
            : 0;

        uint256 rateRemaining = secondRemaining < minuteRemaining ? secondRemaining : minuteRemaining;
        uint256 effectiveRemaining = remaining < rateRemaining ? remaining : rateRemaining;

        return (effectiveRemaining > 0, effectiveRemaining);
    }

    // ---------------------------------------------------------------------
    // Rate limiting
    // ---------------------------------------------------------------------
    function getRateLimitConfig() external view returns (RateLimitConfig memory) {
        return rateLimitConfig;
    }

    function getCurrentRate(address subscriber) external view returns (uint256, uint256) {
        RateTracker storage rt = _rateTrackers[subscriber];
        return (rt.callsThisSecond, rt.callsThisMinute);
    }

    function isRateLimited(address subscriber) external view returns (bool) {
        return _isRateLimited(subscriber);
    }

    // ---------------------------------------------------------------------
    // Usage queries
    // ---------------------------------------------------------------------
    function getUsageSnapshot(address subscriber, bytes32 subscriptionId)
        external
        view
        returns (UsageSnapshot memory)
    {
        return _usageSnapshots[subscriber][subscriptionId];
    }

    function getCycleUsage(address subscriber, bytes32 subscriptionId)
        external
        view
        returns (uint256, uint256, uint256)
    {
        ISubscriptionModule subModule = ISubscriptionModule(subscriptionContract);
        return subModule.getCurrentCycleUsage(subscriptionId);
    }

    function getOverageAmount(address subscriber, bytes32 subscriptionId)
        external
        view
        returns (uint256, uint256)
    {
        ISubscriptionModule subModule = ISubscriptionModule(subscriptionContract);
        (uint256 used, uint256 included, uint256 overage) = subModule.getCurrentCycleUsage(subscriptionId);

        if (overage == 0) return (0, 0);

        uint256 perCallCost = subModule.getOverageRate(subscriptionId);
        return (overage, overage * perCallCost);
    }

    // ---------------------------------------------------------------------
    // Admin
    // ---------------------------------------------------------------------
    function setRateLimitConfig(uint256 maxCallsPerSecond, uint256 maxCallsPerMinute)
        external
        onlyACRole(accessControl.ADMIN_ROLE())
    {
        if (maxCallsPerSecond == 0 || maxCallsPerMinute == 0) revert SafeExecution.ZeroAmount();
        if (maxCallsPerSecond > maxCallsPerMinute) revert SafeExecution.SlippageExceeded(maxCallsPerMinute, maxCallsPerSecond);

        rateLimitConfig.maxCallsPerSecond = maxCallsPerSecond;
        rateLimitConfig.maxCallsPerMinute = maxCallsPerMinute;
        emit RateLimitConfigUpdated(maxCallsPerSecond, maxCallsPerMinute);
    }

    function setBurstConfig(uint256 burstLimit, uint256 burstWindowSeconds)
        external
        onlyACRole(accessControl.ADMIN_ROLE())
    {
        if (burstLimit == 0 || burstWindowSeconds == 0) revert SafeExecution.ZeroAmount();
        rateLimitConfig.burstLimit = burstLimit;
        rateLimitConfig.burstWindowSeconds = burstWindowSeconds;
        emit BurstWindowConfigUpdated(burstLimit, burstWindowSeconds);
    }

    function setSubscriptionContract(address subscriptionContract_)
        external
        onlyACRole(accessControl.ADMIN_ROLE())
    {
        if (subscriptionContract_ == address(0)) revert SafeExecution.ZeroAddress();
        subscriptionContract = subscriptionContract_;
    }

    function pause() external onlyACRole(accessControl.ADMIN_ROLE()) {
        _paused = true;
    }

    function unpause() external onlyACRole(accessControl.ADMIN_ROLE()) {
        _paused = false;
    }

    // ---------------------------------------------------------------------
    // Internal
    // ---------------------------------------------------------------------
    function _isRateLimited(address subscriber) internal view returns (bool) {
        RateTracker storage rt = _rateTrackers[subscriber];

        // Check per-second limit
        if (block.timestamp - rt.secondWindowStart >= 1) {
            // Window rolled - not rate limited for seconds
        } else if (rt.callsThisSecond >= rateLimitConfig.maxCallsPerSecond) {
            return true;
        }

        // Check per-minute limit
        if (block.timestamp - rt.minuteWindowStart >= 1 minutes) {
            // Window rolled - not rate limited for minutes
        } else if (rt.callsThisMinute >= rateLimitConfig.maxCallsPerMinute) {
            return true;
        }

        // Check burst limit
        if (block.timestamp - rt.burstWindowStart <= rateLimitConfig.burstWindowSeconds) {
            if (rt.burstCalls >= rateLimitConfig.burstLimit) {
                return true;
            }
        }

        return false;
    }

    function _updateRateTracker(address subscriber) internal {
        RateTracker storage rt = _rateTrackers[subscriber];

        // Roll second window
        if (block.timestamp - rt.secondWindowStart >= 1) {
            rt.callsThisSecond = 1;
            rt.secondWindowStart = block.timestamp;
        } else {
            rt.callsThisSecond++;
        }

        // Roll minute window
        if (block.timestamp - rt.minuteWindowStart >= 1 minutes) {
            rt.callsThisMinute = 1;
            rt.minuteWindowStart = block.timestamp;
        } else {
            rt.callsThisMinute++;
        }

        // Roll burst window
        if (block.timestamp - rt.burstWindowStart > rateLimitConfig.burstWindowSeconds) {
            rt.burstCalls = 1;
            rt.burstWindowStart = block.timestamp;
        } else {
            rt.burstCalls++;
        }
    }

    function _rollWindows(RateTracker storage rt) internal {
        // Roll second window
        if (block.timestamp - rt.secondWindowStart >= 1) {
            rt.callsThisSecond = 0;
            rt.secondWindowStart = block.timestamp;
        }

        // Roll minute window
        if (block.timestamp - rt.minuteWindowStart >= 1 minutes) {
            rt.callsThisMinute = 0;
            rt.minuteWindowStart = block.timestamp;
        }

        // Roll burst window
        if (block.timestamp - rt.burstWindowStart > rateLimitConfig.burstWindowSeconds) {
            rt.burstCalls = 0;
            rt.burstWindowStart = block.timestamp;
        }
    }

    function _updateUsageSnapshot(address subscriber, bytes32 subscriptionId) internal {
        UsageSnapshot storage snap = _usageSnapshots[subscriber][subscriptionId];
        snap.lastCallTimestamp = block.timestamp;
        snap.callsThisCycle++;
        snap.callsToday++;

        // Roll daily window
        if (block.timestamp - _dailyWindowStart[subscriber] >= 1 days) {
            _dailyCallCount[subscriber] = 0;
            snap.callsToday = 1;
            _dailyWindowStart[subscriber] = block.timestamp;
        }
        _dailyCallCount[subscriber]++;
    }
}
