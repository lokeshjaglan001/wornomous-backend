// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @title ISubscriptionModule
/// @notice Interface for the WORNOMOUS real-time subscription system.
interface ISubscriptionModule {
    // ---------------------------------------------------------------------
    // Enums
    // ---------------------------------------------------------------------
    enum PlanTier {
        None,
        Free,
        Standard,
        Enterprise
    }

    enum SubscriptionStatus {
        None,
        Active,
        PastDue,
        Cancelled,
        Expired
    }

    // ---------------------------------------------------------------------
    // Structs
    // ---------------------------------------------------------------------
    struct Plan {
        bytes32 planId;
        string name;
        PlanTier tier;
        uint256 monthlyPrice; // in USDC wei (6 decimals) or native token wei
        uint256 includedCalls; // 0 for Enterprise = unlimited
        uint256 perCallCost; // overage cost per call (in USDC wei); 0 for Free/Standard
        bool active;
    }

    struct Subscription {
        bytes32 subscriptionId;
        address subscriber;
        bytes32 planId;
        PlanTier tier;
        SubscriptionStatus status;
        uint256 billingCycleStart;
        uint256 billingCycleEnd;
        uint256 callsUsedInCycle;
        uint256 lastPaymentTimestamp;
        uint256 totalCallsLifetime;
        uint256 totalPaidLifetime;
    }

    struct UsageRecord {
        uint256 timestamp;
        uint256 callCount;
        bytes32 moduleId;
    }

    // ---------------------------------------------------------------------
    // Events
    // ---------------------------------------------------------------------
    event PlanCreated(bytes32 indexed planId, string name, PlanTier tier, uint256 monthlyPrice, uint256 includedCalls, uint256 perCallCost);
    event PlanUpdated(bytes32 indexed planId, uint256 monthlyPrice, uint256 includedCalls, uint256 perCallCost);
    event PlanDeactivated(bytes32 indexed planId);
    event SubscriptionCreated(bytes32 indexed subscriptionId, address indexed subscriber, bytes32 planId, PlanTier tier);
    event SubscriptionUpgraded(bytes32 indexed subscriptionId, bytes32 oldPlanId, bytes32 newPlanId, PlanTier oldTier, PlanTier newTier);
    event SubscriptionDowngraded(bytes32 indexed subscriptionId, bytes32 oldPlanId, bytes32 newPlanId, PlanTier oldTier, PlanTier newTier);
    event SubscriptionCancelled(bytes32 indexed subscriptionId);
    event SubscriptionRenewed(bytes32 indexed subscriptionId, uint256 newCycleEnd);
    event PaymentProcessed(bytes32 indexed subscriptionId, address indexed subscriber, uint256 amount, bool success);
    event UsageRecorded(bytes32 indexed subscriptionId, address indexed subscriber, uint256 callCount, bytes32 moduleId);
    event OverageCharged(bytes32 indexed subscriptionId, uint256 overageCalls, uint256 overageAmount);
    event SubscriptionReactivated(bytes32 indexed subscriptionId);

    // ---------------------------------------------------------------------
    // Admin
    // ---------------------------------------------------------------------
    function createPlan(
        bytes32 planId,
        string calldata name,
        PlanTier tier,
        uint256 monthlyPrice,
        uint256 includedCalls,
        uint256 perCallCost
    ) external;

    function updatePlan(
        bytes32 planId,
        uint256 monthlyPrice,
        uint256 includedCalls,
        uint256 perCallCost
    ) external;

    function deactivatePlan(bytes32 planId) external;

    // ---------------------------------------------------------------------
    // User actions
    // ---------------------------------------------------------------------
    function subscribe(bytes32 planId) external returns (bytes32 subscriptionId);

    function upgradePlan(bytes32 subscriptionId, bytes32 newPlanId) external;

    function downgradePlan(bytes32 subscriptionId, bytes32 newPlanId) external;

    function cancelSubscription(bytes32 subscriptionId) external;

    function renewSubscription(bytes32 subscriptionId) external;

    // ---------------------------------------------------------------------
    // Usage tracking (called by APIUsageTracker or authorized callers)
    // ---------------------------------------------------------------------
    function recordUsage(bytes32 subscriptionId, uint256 callCount, bytes32 moduleId) external;

    function recordUsageBatch(bytes32[] calldata subscriptionIds, uint256[] calldata callCounts, bytes32 moduleId) external;

    // ---------------------------------------------------------------------
    // Views
    // ---------------------------------------------------------------------
    function getSubscription(bytes32 subscriptionId) external view returns (Subscription memory);

    function getPlan(bytes32 planId) external view returns (Plan memory);

    function getActiveSubscription(address subscriber) external view returns (bytes32 subscriptionId);

    function canMakeApiCall(bytes32 subscriptionId) external view returns (bool allowed, uint256 remainingCalls);

    function getCurrentCycleUsage(bytes32 subscriptionId) external view returns (uint256 used, uint256 included, uint256 overage);

    function getOverageRate(bytes32 subscriptionId) external view returns (uint256 perCallCost);

    function isSubscriptionActive(bytes32 subscriptionId) external view returns (bool);
}
