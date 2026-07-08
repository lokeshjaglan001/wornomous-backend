// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {ReentrancyGuardUpgradeable} from
    "@openzeppelin/contracts-upgradeable/utils/ReentrancyGuardUpgradeable.sol";

import {WORNOMOUSBase} from "./WORNOMOUSBase.sol";
import {SafeExecution} from "../libraries/SafeExecution.sol";

/// @title PlanRegistry
/// @notice Immutable configuration store for subscription plan parameters and pricing.
///         Separated from SubscriptionContract so pricing can be updated via timelock
///         without touching the subscription lifecycle logic.
///
/// @dev Storage pattern:
///      - Plan configs are stored by planId hash
///      - Pricing history is maintained for audit trails
///      - Discount/coupon system for promotional pricing
///      - Volume discount tiers for enterprise customers
contract PlanRegistry is Initializable, WORNOMOUSBase, ReentrancyGuardUpgradeable {
    // ---------------------------------------------------------------------
    // Types
    // ---------------------------------------------------------------------
    struct PlanConfig {
        bytes32 planId;
        string name;
        string description;
        uint256 basePrice; // monthly base price in USDC wei
        uint256 includedCalls;
        uint256 perCallCost; // overage cost per call
        bool active;
        uint256 createdAt;
        uint256 updatedAt;
    }

    struct PricingTier {
        uint256 minCalls; // minimum calls for this tier
        uint256 maxCalls; // maximum calls (type(uint256).max for unlimited)
        uint256 perCallRate; // rate per call in basis points of base price
        uint256 discountBps; // discount in basis points
    }

    struct Coupon {
        bytes32 couponCode;
        uint256 discountBps; // discount percentage in basis points
        uint256 maxUses; // 0 = unlimited
        uint256 usedCount;
        uint256 expiresAt;
        bool active;
    }

    struct VolumeDiscount {
        uint256 minSubscribers; // minimum subscriber count for this tier
        uint256 discountBps; // discount in basis points
        bool active;
    }

    // ---------------------------------------------------------------------
    // Storage
    // ---------------------------------------------------------------------
    mapping(bytes32 => PlanConfig) public planConfigs; // planId => config
    mapping(bytes32 => PricingTier[]) public pricingTiers; // planId => tiered pricing
    mapping(bytes32 => Coupon) public coupons; // couponCode => Coupon
    mapping(uint256 => VolumeDiscount) public volumeDiscounts; // tier index => VolumeDiscount

    // Plan lookup by name
    mapping(string => bytes32) public planNameToId;

    // Analytics
    mapping(bytes32 => uint256) public planSubscriberCount; // planId => active subscribers
    mapping(bytes32 => uint256) public planTotalRevenue; // planId => total revenue generated

    uint256 public volumeDiscountCount;
    uint256[44] private __gap;

    // ---------------------------------------------------------------------
    // Events
    // ---------------------------------------------------------------------
    event PlanConfigCreated(bytes32 indexed planId, string name, uint256 basePrice, uint256 includedCalls);
    event PlanConfigUpdated(bytes32 indexed planId, uint256 basePrice, uint256 includedCalls);
    event PricingTierAdded(bytes32 indexed planId, uint256 minCalls, uint256 maxCalls, uint256 perCallRate);
    event CouponCreated(bytes32 indexed couponCode, uint256 discountBps, uint256 maxUses, uint256 expiresAt);
    event CouponUsed(bytes32 indexed couponCode, address indexed user);
    event VolumeDiscountAdded(uint256 indexed tierIndex, uint256 minSubscribers, uint256 discountBps);
    event SubscriberCountUpdated(bytes32 indexed planId, uint256 newCount);

    // ---------------------------------------------------------------------
    // Initializer
    // ---------------------------------------------------------------------
    constructor() {
        _disableInitializers();
    }

    function initialize(address accessControl_) external initializer {
        __WORNOMOUSBase_init(accessControl_);
        __ReentrancyGuard_init();
    }

    // ---------------------------------------------------------------------
    // Plan configuration
    // ---------------------------------------------------------------------
    function createPlanConfig(
        bytes32 planId,
        string calldata name,
        string calldata description,
        uint256 basePrice,
        uint256 includedCalls,
        uint256 perCallCost
    ) external onlyACRole(accessControl.ADMIN_ROLE()) {
        if (planConfigs[planId].createdAt != 0) revert SafeExecution.Unauthorized(msg.sender);

        planConfigs[planId] = PlanConfig({
            planId: planId,
            name: name,
            description: description,
            basePrice: basePrice,
            includedCalls: includedCalls,
            perCallCost: perCallCost,
            active: true,
            createdAt: block.timestamp,
            updatedAt: block.timestamp
        });

        planNameToId[name] = planId;
        emit PlanConfigCreated(planId, name, basePrice, includedCalls);
    }

    function updatePlanConfig(
        bytes32 planId,
        uint256 basePrice,
        uint256 includedCalls,
        uint256 perCallCost
    ) external onlyACRole(accessControl.ADMIN_ROLE()) {
        PlanConfig storage config = planConfigs[planId];
        if (config.createdAt == 0) revert SafeExecution.Unauthorized(msg.sender);

        config.basePrice = basePrice;
        config.includedCalls = includedCalls;
        config.perCallCost = perCallCost;
        config.updatedAt = block.timestamp;

        emit PlanConfigUpdated(planId, basePrice, includedCalls);
    }

    function deactivatePlanConfig(bytes32 planId) external onlyACRole(accessControl.ADMIN_ROLE()) {
        planConfigs[planId].active = false;
    }

    // ---------------------------------------------------------------------
    // Tiered pricing
    // ---------------------------------------------------------------------
    function addPricingTier(
        bytes32 planId,
        uint256 minCalls,
        uint256 maxCalls,
        uint256 perCallRate,
        uint256 discountBps
    ) external onlyACRole(accessControl.ADMIN_ROLE()) {
        pricingTiers[planId].push(PricingTier({
            minCalls: minCalls,
            maxCalls: maxCalls,
            perCallRate: perCallRate,
            discountBps: discountBps
        }));

        emit PricingTierAdded(planId, minCalls, maxCalls, perCallRate);
    }

    function getPricingTierCount(bytes32 planId) external view returns (uint256) {
        return pricingTiers[planId].length;
    }

    // ---------------------------------------------------------------------
    // Coupons
    // ---------------------------------------------------------------------
    function createCoupon(
        bytes32 couponCode,
        uint256 discountBps,
        uint256 maxUses,
        uint256 expiresAt
    ) external onlyACRole(accessControl.ADMIN_ROLE()) {
        if (coupons[couponCode].active) revert SafeExecution.Unauthorized(msg.sender);
        if (discountBps > 5000) revert SafeExecution.SlippageExceeded(5000, discountBps); // max 50% discount

        coupons[couponCode] = Coupon({
            couponCode: couponCode,
            discountBps: discountBps,
            maxUses: maxUses,
            usedCount: 0,
            expiresAt: expiresAt,
            active: true
        });

        emit CouponCreated(couponCode, discountBps, maxUses, expiresAt);
    }

    function redeemCoupon(bytes32 couponCode, address user) external returns (uint256 discountBps) {
        Coupon storage c = coupons[couponCode];
        if (!c.active) revert SafeExecution.Unauthorized(user);
        if (c.expiresAt != 0 && block.timestamp > c.expiresAt) revert SafeExecution.DeadlineExceeded(c.expiresAt, block.timestamp);
        if (c.maxUses != 0 && c.usedCount >= c.maxUses) revert SafeExecution.Unauthorized(user);

        c.usedCount++;
        discountBps = c.discountBps;
        emit CouponUsed(couponCode, user);
    }

    function isCouponValid(bytes32 couponCode) external view returns (bool) {
        Coupon storage c = coupons[couponCode];
        if (!c.active) return false;
        if (c.expiresAt != 0 && block.timestamp > c.expiresAt) return false;
        if (c.maxUses != 0 && c.usedCount >= c.maxUses) return false;
        return true;
    }

    // ---------------------------------------------------------------------
    // Volume discounts
    // ---------------------------------------------------------------------
    function addVolumeDiscount(uint256 minSubscribers, uint256 discountBps)
        external
        onlyACRole(accessControl.ADMIN_ROLE())
    {
        uint256 idx = volumeDiscountCount;
        volumeDiscounts[idx] = VolumeDiscount({
            minSubscribers: minSubscribers,
            discountBps: discountBps,
            active: true
        });
        volumeDiscountCount++;
        emit VolumeDiscountAdded(idx, minSubscribers, discountBps);
    }

    function getVolumeDiscount(uint256 subscriberCount) external view returns (uint256 discountBps) {
        for (uint256 i; i < volumeDiscountCount; ++i) {
            VolumeDiscount storage vd = volumeDiscounts[i];
            if (vd.active && subscriberCount >= vd.minSubscribers) {
                discountBps = vd.discountBps; // keep highest matching tier
            }
        }
    }

    // ---------------------------------------------------------------------
    // Subscriber tracking
    // ---------------------------------------------------------------------
    function incrementSubscriberCount(bytes32 planId) external {
        planSubscriberCount[planId]++;
        emit SubscriberCountUpdated(planId, planSubscriberCount[planId]);
    }

    function decrementSubscriberCount(bytes32 planId) external {
        if (planSubscriberCount[planId] > 0) {
            planSubscriberCount[planId]--;
            emit SubscriberCountUpdated(planId, planSubscriberCount[planId]);
        }
    }

    function addRevenue(bytes32 planId, uint256 amount) external {
        planTotalRevenue[planId] += amount;
    }

    // ---------------------------------------------------------------------
    // Views
    // ---------------------------------------------------------------------
    function getPlanConfig(bytes32 planId) external view returns (PlanConfig memory) {
        return planConfigs[planId];
    }

    function getPlanIdByName(string calldata name) external view returns (bytes32) {
        return planNameToId[name];
    }

    function getCoupon(bytes32 couponCode) external view returns (Coupon memory) {
        return coupons[couponCode];
    }

    function getVolumeDiscountCount() external view returns (uint256) {
        return volumeDiscountCount;
    }
}
