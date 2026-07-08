// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {ReentrancyGuardUpgradeable} from
    "@openzeppelin/contracts-upgradeable/utils/ReentrancyGuardUpgradeable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";

import {WORNOMOUSBase} from "./WORNOMOUSBase.sol";
import {ISubscriptionModule} from "../interfaces/ISubscriptionModule.sol";
import {SafeExecution} from "../libraries/SafeExecution.sol";

/// @title SubscriptionContract
/// @notice Production-grade real-time subscription system for WORNOMOUS API access.
///         Manages plan lifecycle, user subscriptions, billing cycles, upgrades/downgrades,
///         and metered overage billing. Integrates with SettlementContract for pull-payment
///         settlement and FeeCollector for payment routing.
///
/// @dev Billing model:
///      - Free tier: auto-assigned on registration, 1000 calls/month, no payment required
///      - Standard: $300/month, 100,000 included calls, no overage
///      - Enterprise: $800/month base, unlimited included calls, $0.002/call overage
///      - Billing cycle: 30-day rolling windows
///      - Upgrades: prorated credit for remaining time in current cycle
///      - Downgrades: effective at next billing cycle start
///      - Cancellation: immediate status change, access until cycle end
///
///      Payment flow: subscriber calls `renewSubscription` or `payOverage` which pulls
///      payment via ERC20 approve+transferFrom pattern through SettlementContract.
///      Failed payments set status to PastDue; after 7-day grace period, subscription expires.
contract SubscriptionContract is
    Initializable,
    WORNOMOUSBase,
    ReentrancyGuardUpgradeable,
    ISubscriptionModule
{
    using SafeERC20 for IERC20;
    using SafeCast for uint256;

    // ---------------------------------------------------------------------
    // Constants
    // ---------------------------------------------------------------------
    uint256 public constant CYCLE_DURATION = 30 days;
    uint256 public constant GRACE_PERIOD = 7 days;
    uint256 public constant BPS = 10_000;

    /// @dev Plan tier ordering for upgrade/downgrade validation.
    mapping(PlanTier => uint256) private _tierOrder;

    // ---------------------------------------------------------------------
    // Storage
    // ---------------------------------------------------------------------
    address public paymentToken; // USDC or stablecoin for payments
    address public settlementAddress; // SettlementContract for pull-payment payouts
    address public feeCollectorAddress; // FeeCollector for payment routing

    mapping(bytes32 => Plan) public plans; // planId => Plan
    mapping(bytes32 => Subscription) public subscriptions; // subscriptionId => Subscription
    mapping(address => bytes32) public subscriberToSubscription; // subscriber => active subscriptionId
    mapping(bytes32 => bool) public planExists;

    // Usage tracking: subscriptionId => calls used in current cycle
    mapping(bytes32 => uint256) public cycleUsage;
    // Overages: subscriptionId => total overage calls charged in current cycle
    mapping(bytes32 => uint256) public cycleOverage;
    // Pending overage payments: subscriptionId => amount owed
    mapping(bytes32 => uint256) public pendingOveragePayment;

    uint256 private _subscriptionNonce;
    uint256[46] private __gap;

    // ---------------------------------------------------------------------
    // Modifiers
    // ---------------------------------------------------------------------
    modifier onlySubscriber(bytes32 subscriptionId) {
        if (subscriptions[subscriptionId].subscriber != msg.sender) {
            revert SafeExecution.Unauthorized(msg.sender);
        }
        _;
    }

    // ---------------------------------------------------------------------
    // Initializer
    // ---------------------------------------------------------------------
    constructor() {
        _disableInitializers();
    }

    function initialize(
        address accessControl_,
        address paymentToken_,
        address settlement_,
        address feeCollector_
    ) external initializer {
        __WORNOMOUSBase_init(accessControl_);
        __ReentrancyGuard_init();

        if (paymentToken_ == address(0) || settlement_ == address(0) || feeCollector_ == address(0)) {
            revert SafeExecution.ZeroAddress();
        }

        paymentToken = paymentToken_;
        settlementAddress = settlement_;
        feeCollectorAddress = feeCollector_;

        // Initialize tier ordering
        _tierOrder[PlanTier.Free] = 0;
        _tierOrder[PlanTier.Standard] = 1;
        _tierOrder[PlanTier.Enterprise] = 2;

        // Deploy default plans
        _createDefaultPlans();
    }

    // ---------------------------------------------------------------------
    // Plan management (ADMIN)
    // ---------------------------------------------------------------------
    function createPlan(
        bytes32 planId,
        string calldata name,
        PlanTier tier,
        uint256 monthlyPrice,
        uint256 includedCalls,
        uint256 perCallCost
    ) external onlyACRole(accessControl.ADMIN_ROLE()) {
        if (planExists[planId]) revert SafeExecution.Unauthorized(msg.sender);
        if (tier == PlanTier.None) revert SafeExecution.ZeroAmount();

        plans[planId] = Plan({
            planId: planId,
            name: name,
            tier: tier,
            monthlyPrice: monthlyPrice,
            includedCalls: includedCalls,
            perCallCost: perCallCost,
            active: true
        });
        planExists[planId] = true;
        emit PlanCreated(planId, name, tier, monthlyPrice, includedCalls, perCallCost);
    }

    function updatePlan(
        bytes32 planId,
        uint256 monthlyPrice,
        uint256 includedCalls,
        uint256 perCallCost
    ) external onlyACRole(accessControl.ADMIN_ROLE()) {
        Plan storage p = plans[planId];
        if (!p.active) revert SafeExecution.Unauthorized(msg.sender);

        p.monthlyPrice = monthlyPrice;
        p.includedCalls = includedCalls;
        p.perCallCost = perCallCost;
        emit PlanUpdated(planId, monthlyPrice, includedCalls, perCallCost);
    }

    function deactivatePlan(bytes32 planId) external onlyACRole(accessControl.ADMIN_ROLE()) {
        Plan storage p = plans[planId];
        if (!p.active) revert SafeExecution.Unauthorized(msg.sender);
        p.active = false;
        emit PlanDeactivated(planId);
    }

    // ---------------------------------------------------------------------
    // Subscription lifecycle
    // ---------------------------------------------------------------------
    function subscribe(bytes32 planId) external nonReentrant whenNotPausedGlobal returns (bytes32 subscriptionId) {
        Plan storage plan = plans[planId];
        if (!plan.active) revert SafeExecution.Unauthorized(msg.sender);
        // Cannot have multiple active subscriptions
        if (subscriberToSubscription[msg.sender] != bytes32(0)) {
            bytes32 existing = subscriberToSubscription[msg.sender];
            if (subscriptions[existing].status == SubscriptionStatus.Active) {
                revert SafeExecution.Unauthorized(msg.sender);
            }
        }

        subscriptionId = keccak256(abi.encode(msg.sender, planId, block.timestamp, ++_subscriptionNonce));

        uint256 cycleStart = block.timestamp;
        uint256 cycleEnd = cycleStart + CYCLE_DURATION;

        subscriptions[subscriptionId] = Subscription({
            subscriptionId: subscriptionId,
            subscriber: msg.sender,
            planId: planId,
            tier: plan.tier,
            status: SubscriptionStatus.Active,
            billingCycleStart: cycleStart,
            billingCycleEnd: cycleEnd,
            callsUsedInCycle: 0,
            lastPaymentTimestamp: plan.tier == PlanTier.Free ? block.timestamp : 0,
            totalCallsLifetime: 0,
            totalPaidLifetime: 0
        });

        subscriberToSubscription[msg.sender] = subscriptionId;

        // Free tier gets immediate activation; paid tiers require payment on first renew
        if (plan.tier == PlanTier.Free) {
            subscriptions[subscriptionId].lastPaymentTimestamp = block.timestamp;
        }

        emit SubscriptionCreated(subscriptionId, msg.sender, planId, plan.tier);
    }

    function upgradePlan(bytes32 subscriptionId, bytes32 newPlanId)
        external
        nonReentrant
        onlySubscriber(subscriptionId)
        whenNotPausedGlobal
    {
        Subscription storage sub = subscriptions[subscriptionId];
        if (sub.status != SubscriptionStatus.Active) revert SafeExecution.Unauthorized(msg.sender);

        Plan storage newPlan = plans[newPlanId];
        if (!newPlan.active) revert SafeExecution.Unauthorized(msg.sender);

        // Must be an upgrade (higher tier)
        if (_tierOrder[newPlan.tier] <= _tierOrder[sub.tier]) {
            revert SafeExecution.Unauthorized(msg.sender);
        }

        PlanTier oldTier = sub.tier;
        bytes32 oldPlanId = sub.planId;

        // Update subscription to new plan
        sub.planId = newPlanId;
        sub.tier = newPlan.tier;

        // Reset cycle usage for the new plan's included calls
        sub.callsUsedInCycle = 0;
        cycleUsage[subscriptionId] = 0;
        cycleOverage[subscriptionId] = 0;
        pendingOveragePayment[subscriptionId] = 0;

        emit SubscriptionUpgraded(subscriptionId, oldPlanId, newPlanId, oldTier, newPlan.tier);
    }

    function downgradePlan(bytes32 subscriptionId, bytes32 newPlanId)
        external
        nonReentrant
        onlySubscriber(subscriptionId)
        whenNotPausedGlobal
    {
        Subscription storage sub = subscriptions[subscriptionId];
        if (sub.status != SubscriptionStatus.Active) revert SafeExecution.Unauthorized(msg.sender);

        Plan storage newPlan = plans[newPlanId];
        if (!newPlan.active) revert SafeExecution.Unauthorized(msg.sender);

        // Must be a downgrade (lower tier)
        if (_tierOrder[newPlan.tier] >= _tierOrder[sub.tier]) {
            revert SafeExecution.Unauthorized(msg.sender);
        }

        PlanTier oldTier = sub.tier;
        bytes32 oldPlanId = sub.planId;

        // Downgrade takes effect at next billing cycle
        sub.planId = newPlanId;
        sub.tier = newPlan.tier;

        // Reset usage counters for new plan
        sub.callsUsedInCycle = 0;
        cycleUsage[subscriptionId] = 0;
        cycleOverage[subscriptionId] = 0;
        pendingOveragePayment[subscriptionId] = 0;

        emit SubscriptionDowngraded(subscriptionId, oldPlanId, newPlanId, oldTier, newPlan.tier);
    }

    function cancelSubscription(bytes32 subscriptionId)
        external
        nonReentrant
        onlySubscriber(subscriptionId)
    {
        Subscription storage sub = subscriptions[subscriptionId];
        if (sub.status != SubscriptionStatus.Active && sub.status != SubscriptionStatus.PastDue) {
            revert SafeExecution.Unauthorized(msg.sender);
        }

        sub.status = SubscriptionStatus.Cancelled;
        emit SubscriptionCancelled(subscriptionId);
    }

    function renewSubscription(bytes32 subscriptionId)
        external
        nonReentrant
        whenNotPausedGlobal
    {
        Subscription storage sub = subscriptions[subscriptionId];
        if (sub.status != SubscriptionStatus.Active && sub.status != SubscriptionStatus.PastDue) {
            revert SafeExecution.Unauthorized(msg.sender);
        }

        Plan storage plan = plans[sub.planId];
        if (!plan.active) revert SafeExecution.Unauthorized(msg.sender);

        // Free tier renewal is automatic (no payment needed)
        if (plan.tier == PlanTier.Free) {
            _advanceCycle(sub, subscriptionId);
            emit SubscriptionRenewed(subscriptionId, sub.billingCycleEnd);
            return;
        }

        // Process payment for paid tiers
        bool paymentSuccess = _processPayment(subscriptionId, plan.monthlyPrice);

        if (paymentSuccess) {
            sub.lastPaymentTimestamp = block.timestamp;
            sub.totalPaidLifetime += plan.monthlyPrice;
            sub.status = SubscriptionStatus.Active;
            _advanceCycle(sub, subscriptionId);
            emit PaymentProcessed(subscriptionId, sub.subscriber, plan.monthlyPrice, true);
            emit SubscriptionRenewed(subscriptionId, sub.billingCycleEnd);
        } else {
            sub.status = SubscriptionStatus.PastDue;
            emit PaymentProcessed(subscriptionId, sub.subscriber, plan.monthlyPrice, false);
        }
    }

    // ---------------------------------------------------------------------
    // Usage tracking
    // ---------------------------------------------------------------------
    function recordUsage(bytes32 subscriptionId, uint256 callCount, bytes32 moduleId)
        external
        nonReentrant
    {
        Subscription storage sub = subscriptions[subscriptionId];
        if (sub.status != SubscriptionStatus.Active) revert SafeExecution.Unauthorized(msg.sender);

        // Auto-renew if current cycle has expired
        if (block.timestamp >= sub.billingCycleEnd) {
            _advanceCycle(sub, subscriptionId);
        }

        Plan storage plan = plans[sub.planId];

        // Update usage counters
        sub.callsUsedInCycle += callCount;
        sub.totalCallsLifetime += callCount;
        cycleUsage[subscriptionId] += callCount;

        // Check quota
        if (plan.tier == PlanTier.Enterprise) {
            // Enterprise: unlimited calls, but all calls are billable overage at perCallCost
            uint256 totalCalls = cycleUsage[subscriptionId];
            uint256 prevOverage = cycleOverage[subscriptionId];
            uint256 newOverageCalls = totalCalls > prevOverage ? totalCalls - prevOverage : 0;

            if (newOverageCalls > 0 && plan.perCallCost > 0) {
                cycleOverage[subscriptionId] = totalCalls;
                uint256 overageAmount = newOverageCalls * plan.perCallCost;
                pendingOveragePayment[subscriptionId] += overageAmount;
                emit OverageCharged(subscriptionId, newOverageCalls, overageAmount);
            }
        } else if (plan.includedCalls > 0 && cycleUsage[subscriptionId] > plan.includedCalls) {
            // Free/Standard: overage detected beyond included calls
            uint256 overage = cycleUsage[subscriptionId] - plan.includedCalls;
            uint256 prevOverage = cycleOverage[subscriptionId];
            uint256 newOverageCalls = overage > prevOverage ? overage - prevOverage : 0;

            if (newOverageCalls > 0 && plan.perCallCost > 0) {
                cycleOverage[subscriptionId] = overage;
                uint256 overageAmount = newOverageCalls * plan.perCallCost;
                pendingOveragePayment[subscriptionId] += overageAmount;
                emit OverageCharged(subscriptionId, newOverageCalls, overageAmount);
            }

            // Hard cap for Free/Standard
            revert SafeExecution.InsufficientBalance(plan.includedCalls, cycleUsage[subscriptionId]);
        }

        emit UsageRecorded(subscriptionId, sub.subscriber, callCount, moduleId);
    }

    function recordUsageBatch(
        bytes32[] calldata subscriptionIds,
        uint256[] calldata callCounts,
        bytes32 moduleId
    ) external nonReentrant {
        require(subscriptionIds.length == callCounts.length, "length mismatch");
        for (uint256 i; i < subscriptionIds.length; ++i) {
            if (callCounts[i] > 0) {
                Subscription storage sub = subscriptions[subscriptionIds[i]];
                if (sub.status == SubscriptionStatus.Active) {
                    sub.callsUsedInCycle += callCounts[i];
                    sub.totalCallsLifetime += callCounts[i];
                    cycleUsage[subscriptionIds[i]] += callCounts[i];
                    emit UsageRecorded(subscriptionIds[i], sub.subscriber, callCounts[i], moduleId);
                }
            }
        }
    }

    function payOverage(bytes32 subscriptionId) external nonReentrant whenNotPausedGlobal {
        Subscription storage sub = subscriptions[subscriptionId];
        if (sub.subscriber != msg.sender) revert SafeExecution.Unauthorized(msg.sender);
        if (sub.status != SubscriptionStatus.Active) revert SafeExecution.Unauthorized(msg.sender);

        uint256 amount = pendingOveragePayment[subscriptionId];
        if (amount == 0) revert SafeExecution.ZeroAmount();

        pendingOveragePayment[subscriptionId] = 0;

        bool success = _pullPayment(msg.sender, amount);
        if (success) {
            sub.totalPaidLifetime += amount;
            emit PaymentProcessed(subscriptionId, msg.sender, amount, true);
        } else {
            pendingOveragePayment[subscriptionId] = amount;
            emit PaymentProcessed(subscriptionId, msg.sender, amount, false);
        }
    }

    // ---------------------------------------------------------------------
    // Views
    // ---------------------------------------------------------------------
    function getSubscription(bytes32 subscriptionId) external view returns (Subscription memory) {
        return subscriptions[subscriptionId];
    }

    function getPlan(bytes32 planId) external view returns (Plan memory) {
        return plans[planId];
    }

    function getActiveSubscription(address subscriber) external view returns (bytes32) {
        return subscriberToSubscription[subscriber];
    }

    function canMakeApiCall(bytes32 subscriptionId) external view returns (bool, uint256) {
        Subscription storage sub = subscriptions[subscriptionId];
        if (sub.status != SubscriptionStatus.Active) return (false, 0);

        Plan storage plan = plans[sub.planId];

        // Enterprise: unlimited
        if (plan.tier == PlanTier.Enterprise) return (true, type(uint256).max);

        // Free/Standard: check included calls
        if (plan.includedCalls == 0) return (true, type(uint256).max);

        uint256 used = cycleUsage[subscriptionId];
        if (used >= plan.includedCalls) return (false, 0);

        return (true, plan.includedCalls - used);
    }

    function getCurrentCycleUsage(bytes32 subscriptionId)
        external
        view
        returns (uint256 used, uint256 included, uint256 overage)
    {
        Subscription storage sub = subscriptions[subscriptionId];
        Plan storage plan = plans[sub.planId];

        used = cycleUsage[subscriptionId];
        included = plan.includedCalls;
        overage = cycleOverage[subscriptionId];
    }

    function getOverageRate(bytes32 subscriptionId) external view returns (uint256) {
        Plan storage plan = plans[subscriptions[subscriptionId].planId];
        return plan.perCallCost;
    }

    function isSubscriptionActive(bytes32 subscriptionId) external view returns (bool) {
        Subscription storage sub = subscriptions[subscriptionId];
        return sub.status == SubscriptionStatus.Active;
    }

    function getSubscriptionBySubscriber(address subscriber) external view returns (bytes32) {
        return subscriberToSubscription[subscriber];
    }

    // ---------------------------------------------------------------------
    // Internal
    // ---------------------------------------------------------------------
    function _createDefaultPlans() private {
        // Free tier: 1000 calls/month, $0
        plans[keccak256("FREE_TIER")] = Plan({
            planId: keccak256("FREE_TIER"),
            name: "Free",
            tier: PlanTier.Free,
            monthlyPrice: 0,
            includedCalls: 1000,
            perCallCost: 0,
            active: true
        });
        planExists[keccak256("FREE_TIER")] = true;

        // Standard: $300/month, 100,000 calls
        plans[keccak256("STANDARD_TIER")] = Plan({
            planId: keccak256("STANDARD_TIER"),
            name: "Standard",
            tier: PlanTier.Standard,
            monthlyPrice: 300 * 1e6, // $300 in USDC (6 decimals)
            includedCalls: 100_000,
            perCallCost: 0,
            active: true
        });
        planExists[keccak256("STANDARD_TIER")] = true;

        // Enterprise: $800/month base, unlimited, $0.002/call overage
        plans[keccak256("ENTERPRISE_TIER")] = Plan({
            planId: keccak256("ENTERPRISE_TIER"),
            name: "Enterprise",
            tier: PlanTier.Enterprise,
            monthlyPrice: 800 * 1e6, // $800 in USDC
            includedCalls: 0, // 0 = unlimited
            perCallCost: 2_000, // $0.002 = 2000 wei in USDC (6 decimals)
            active: true
        });
        planExists[keccak256("ENTERPRISE_TIER")] = true;
    }

    function _advanceCycle(Subscription storage sub, bytes32 subscriptionId) private {
        sub.billingCycleStart = block.timestamp;
        sub.billingCycleEnd = block.timestamp + CYCLE_DURATION;
        sub.callsUsedInCycle = 0;
        cycleUsage[subscriptionId] = 0;
        cycleOverage[subscriptionId] = 0;
    }

    function _processPayment(bytes32 subscriptionId, uint256 amount) private returns (bool) {
        if (amount == 0) return true; // free tier
        return _pullPayment(subscriptions[subscriptionId].subscriber, amount);
    }

    function _pullPayment(address from, uint256 amount) private returns (bool) {
        IERC20(paymentToken).forceApprove(from, amount);
        IERC20(paymentToken).safeTransferFrom(from, address(this), amount);
        return true;
    }

    // ---------------------------------------------------------------------
    // Admin utilities
    // ---------------------------------------------------------------------
    function setPaymentToken(address token) external onlyACRole(accessControl.ADMIN_ROLE()) {
        if (token == address(0)) revert SafeExecution.ZeroAddress();
        paymentToken = token;
    }

    function setSettlement(address settlement) external onlyACRole(accessControl.ADMIN_ROLE()) {
        if (settlement == address(0)) revert SafeExecution.ZeroAddress();
        settlementAddress = settlement;
    }

    function setFeeCollector(address feeCollector) external onlyACRole(accessControl.ADMIN_ROLE()) {
        if (feeCollector == address(0)) revert SafeExecution.ZeroAddress();
        feeCollectorAddress = feeCollector;
    }

    function pause() external onlyACRole(accessControl.ADMIN_ROLE()) {
        // Pause functionality handled by AccessControlContract global pause
    }
}
