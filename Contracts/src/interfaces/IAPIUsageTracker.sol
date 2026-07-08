// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @title IAPIUsageTracker
/// @notice Interface for real-time API usage tracking with metered billing.
interface IAPIUsageTracker {
    // ---------------------------------------------------------------------
    // Structs
    // ---------------------------------------------------------------------
    struct UsageSnapshot {
        uint256 callsThisCycle;
        uint256 callsToday;
        uint256 lastCallTimestamp;
        uint256 totalOverageCalls;
        uint256 totalOverageCharged;
    }

    struct RateLimitConfig {
        uint256 maxCallsPerSecond;
        uint256 maxCallsPerMinute;
        uint256 burstLimit;
        uint256 burstWindowSeconds;
    }

    // ---------------------------------------------------------------------
    // Events
    // ---------------------------------------------------------------------
    event APICallTracked(address indexed subscriber, bytes32 indexed subscriptionId, bytes32 indexed moduleId);
    event RateLimitExceeded(address indexed subscriber, bytes32 indexed subscriptionId, uint256 currentRate, uint256 limit);
    event QuotaExhausted(address indexed subscriber, bytes32 indexed subscriptionId);
    event OverageDetected(address indexed subscriber, bytes32 indexed subscriptionId, uint256 overageCalls);
    event RateLimitConfigUpdated(uint256 maxCallsPerSecond, uint256 maxCallsPerMinute);
    event BurstWindowConfigUpdated(uint256 burstLimit, uint256 burstWindowSeconds);

    // ---------------------------------------------------------------------
    // Core tracking
    // ---------------------------------------------------------------------
    /// @notice Record a single API call. Returns true if allowed, false if rate-limited.
    function trackCall(address subscriber, bytes32 subscriptionId, bytes32 moduleId) external returns (bool allowed);

    /// @notice Record a batch of API calls. Returns number of calls actually allowed.
    function trackCallBatch(address subscriber, bytes32 subscriptionId, uint256 callCount, bytes32 moduleId) external returns (uint256 allowedCalls);

    /// @notice Check if a call is allowed without recording it (dry run).
    function checkAllowance(address subscriber, bytes32 subscriptionId) external view returns (bool allowed, uint256 remainingInQuota);

    // ---------------------------------------------------------------------
    // Rate limiting
    // ---------------------------------------------------------------------
    function getRateLimitConfig() external view returns (RateLimitConfig memory);

    function getCurrentRate(address subscriber) external view returns (uint256 callsThisSecond, uint256 callsThisMinute);

    function isRateLimited(address subscriber) external view returns (bool);

    // ---------------------------------------------------------------------
    // Usage queries
    // ---------------------------------------------------------------------
    function getUsageSnapshot(address subscriber, bytes32 subscriptionId) external view returns (UsageSnapshot memory);

    function getCycleUsage(address subscriber, bytes32 subscriptionId) external view returns (uint256 callsUsed, uint256 callsIncluded, uint256 overageCalls);

    function getOverageAmount(address subscriber, bytes32 subscriptionId) external view returns (uint256 overageCalls, uint256 overageCost);

    // ---------------------------------------------------------------------
    // Admin
    // ---------------------------------------------------------------------
    function setRateLimitConfig(uint256 maxCallsPerSecond, uint256 maxCallsPerMinute) external;

    function setBurstConfig(uint256 burstLimit, uint256 burstWindowSeconds) external;

    function pause() external;

    function unpause() external;
}
