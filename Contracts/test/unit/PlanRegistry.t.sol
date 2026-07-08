// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {AccessControlContract} from "../../src/core/AccessControlContract.sol";
import {PlanRegistry} from "../../src/core/PlanRegistry.sol";

contract PlanRegistryTest is Test {
    AccessControlContract acl;
    PlanRegistry planRegistry;

    address admin = makeAddr("admin");
    address user1 = makeAddr("user1");

    bytes32 PLAN_A = keccak256("PLAN_A");
    bytes32 PLAN_B = keccak256("PLAN_B");
    bytes32 COUPON_CODE = keccak256("SUMMER2024");

    function setUp() public {
        acl = AccessControlContract(
            address(new ERC1967Proxy(address(new AccessControlContract()), abi.encodeCall(AccessControlContract.initialize, (admin))))
        );

        planRegistry = PlanRegistry(
            address(new ERC1967Proxy(address(new PlanRegistry()), abi.encodeCall(PlanRegistry.initialize, (address(acl)))))
        );
    }

    // ---------------------------------------------------------------------
    // Plan config tests
    // ---------------------------------------------------------------------
    function test_CreatePlanConfig() public {
        vm.prank(admin);
        planRegistry.createPlanConfig(PLAN_A, "Plan A", "Basic plan", 100e6, 5000, 0);

        PlanRegistry.PlanConfig memory config = planRegistry.getPlanConfig(PLAN_A);
        assertEq(config.name, "Plan A");
        assertEq(config.description, "Basic plan");
        assertEq(config.basePrice, 100e6);
        assertEq(config.includedCalls, 5000);
        assertEq(config.perCallCost, 0);
        assertTrue(config.active);
        assertTrue(config.createdAt > 0);
    }

    function test_NonAdminCannotCreatePlan() public {
        vm.prank(user1);
        vm.expectRevert();
        planRegistry.createPlanConfig(PLAN_A, "Plan A", "Basic plan", 100e6, 5000, 0);
    }

    function test_CannotCreateDuplicatePlan() public {
        vm.startPrank(admin);
        planRegistry.createPlanConfig(PLAN_A, "Plan A", "Basic plan", 100e6, 5000, 0);

        vm.expectRevert();
        planRegistry.createPlanConfig(PLAN_A, "Plan A v2", "Updated", 200e6, 10000, 0);
        vm.stopPrank();
    }

    function test_UpdatePlanConfig() public {
        vm.startPrank(admin);
        planRegistry.createPlanConfig(PLAN_A, "Plan A", "Basic plan", 100e6, 5000, 0);
        vm.warp(block.timestamp + 1);
        planRegistry.updatePlanConfig(PLAN_A, 150e6, 7500, 100);
        vm.stopPrank();

        PlanRegistry.PlanConfig memory config = planRegistry.getPlanConfig(PLAN_A);
        assertEq(config.basePrice, 150e6);
        assertEq(config.includedCalls, 7500);
        assertEq(config.perCallCost, 100);
        assertTrue(config.updatedAt > config.createdAt);
    }

    function test_DeactivatePlanConfig() public {
        vm.startPrank(admin);
        planRegistry.createPlanConfig(PLAN_A, "Plan A", "Basic plan", 100e6, 5000, 0);
        planRegistry.deactivatePlanConfig(PLAN_A);
        vm.stopPrank();

        PlanRegistry.PlanConfig memory config = planRegistry.getPlanConfig(PLAN_A);
        assertFalse(config.active);
    }

    function test_GetPlanIdByName() public {
        vm.prank(admin);
        planRegistry.createPlanConfig(PLAN_A, "Plan A", "Basic plan", 100e6, 5000, 0);

        bytes32 planId = planRegistry.getPlanIdByName("Plan A");
        assertEq(planId, PLAN_A);
    }

    // ---------------------------------------------------------------------
    // Pricing tiers tests
    // ---------------------------------------------------------------------
    function test_AddPricingTier() public {
        vm.startPrank(admin);
        planRegistry.addPricingTier(PLAN_A, 0, 1000, 100, 0);
        planRegistry.addPricingTier(PLAN_A, 1001, 10000, 80, 200); // 2% discount
        planRegistry.addPricingTier(PLAN_A, 10001, type(uint256).max, 60, 400); // 4% discount
        vm.stopPrank();

        assertEq(planRegistry.getPricingTierCount(PLAN_A), 3);
    }

    function test_PricingTiersAreStored() public {
        vm.startPrank(admin);
        planRegistry.addPricingTier(PLAN_A, 0, 1000, 100, 0);
        planRegistry.addPricingTier(PLAN_A, 1001, 10000, 80, 200);
        vm.stopPrank();

        assertEq(planRegistry.getPricingTierCount(PLAN_A), 2);

        // Access via the pricingTiers mapping getter (returns tuple)
        (uint256 minCalls1, uint256 maxCalls1, uint256 perCallRate1, uint256 discountBps1) = planRegistry.pricingTiers(PLAN_A, 0);
        assertEq(minCalls1, 0);
        assertEq(maxCalls1, 1000);
        assertEq(perCallRate1, 100);
        assertEq(discountBps1, 0);

        (uint256 minCalls2, uint256 maxCalls2, uint256 perCallRate2, uint256 discountBps2) = planRegistry.pricingTiers(PLAN_A, 1);
        assertEq(minCalls2, 1001);
        assertEq(maxCalls2, 10000);
        assertEq(perCallRate2, 80);
        assertEq(discountBps2, 200);
    }

    // ---------------------------------------------------------------------
    // Coupon tests
    // ---------------------------------------------------------------------
    function test_CreateCoupon() public {
        vm.prank(admin);
        planRegistry.createCoupon(COUPON_CODE, 1000, 100, block.timestamp + 30 days); // 10% discount

        PlanRegistry.Coupon memory coupon = planRegistry.getCoupon(COUPON_CODE);
        assertEq(coupon.discountBps, 1000);
        assertEq(coupon.maxUses, 100);
        assertEq(coupon.usedCount, 0);
        assertTrue(coupon.active);
    }

    function test_RedeemCoupon() public {
        vm.startPrank(admin);
        planRegistry.createCoupon(COUPON_CODE, 1000, 100, block.timestamp + 30 days);
        vm.stopPrank();

        uint256 discount = planRegistry.redeemCoupon(COUPON_CODE, user1);
        assertEq(discount, 1000);

        PlanRegistry.Coupon memory coupon = planRegistry.getCoupon(COUPON_CODE);
        assertEq(coupon.usedCount, 1);
    }

    function test_CouponMaxUses() public {
        vm.startPrank(admin);
        planRegistry.createCoupon(COUPON_CODE, 1000, 2, 0); // max 2 uses
        vm.stopPrank();

        planRegistry.redeemCoupon(COUPON_CODE, user1);
        planRegistry.redeemCoupon(COUPON_CODE, user1);

        vm.expectRevert();
        planRegistry.redeemCoupon(COUPON_CODE, user1);
    }

    function test_CouponExpiration() public {
        vm.startPrank(admin);
        planRegistry.createCoupon(COUPON_CODE, 1000, 0, block.timestamp + 1 days);
        vm.stopPrank();

        // Warp past expiration
        vm.warp(block.timestamp + 2 days);

        vm.expectRevert();
        planRegistry.redeemCoupon(COUPON_CODE, user1);
    }

    function test_IsCouponValid() public {
        vm.startPrank(admin);
        planRegistry.createCoupon(COUPON_CODE, 1000, 100, block.timestamp + 30 days);
        vm.stopPrank();

        assertTrue(planRegistry.isCouponValid(COUPON_CODE));

        // Redeem once
        planRegistry.redeemCoupon(COUPON_CODE, user1);
        assertTrue(planRegistry.isCouponValid(COUPON_CODE)); // still valid (max 100)

        // Warp past expiration
        vm.warp(block.timestamp + 31 days);
        assertFalse(planRegistry.isCouponValid(COUPON_CODE));
    }

    function test_MaxDiscountCap() public {
        vm.prank(admin);
        vm.expectRevert();
        planRegistry.createCoupon(COUPON_CODE, 6000, 100, 0); // 60% > 50% cap
    }

    // ---------------------------------------------------------------------
    // Volume discount tests
    // ---------------------------------------------------------------------
    function test_AddVolumeDiscount() public {
        vm.startPrank(admin);
        planRegistry.addVolumeDiscount(10, 500); // 5% discount at 10+ subscribers
        planRegistry.addVolumeDiscount(50, 1000); // 10% discount at 50+ subscribers
        planRegistry.addVolumeDiscount(100, 2000); // 20% discount at 100+ subscribers
        vm.stopPrank();

        assertEq(planRegistry.getVolumeDiscountCount(), 3);
    }

    function test_GetVolumeDiscount() public {
        vm.startPrank(admin);
        planRegistry.addVolumeDiscount(10, 500);
        planRegistry.addVolumeDiscount(50, 1000);
        planRegistry.addVolumeDiscount(100, 2000);
        vm.stopPrank();

        // Below minimum
        assertEq(planRegistry.getVolumeDiscount(5), 0);

        // First tier
        assertEq(planRegistry.getVolumeDiscount(10), 500);

        // Second tier
        assertEq(planRegistry.getVolumeDiscount(50), 1000);

        // Third tier
        assertEq(planRegistry.getVolumeDiscount(100), 2000);

        // Above all tiers
        assertEq(planRegistry.getVolumeDiscount(200), 2000); // returns highest matching
    }

    // ---------------------------------------------------------------------
    // Subscriber tracking tests
    // ---------------------------------------------------------------------
    function test_IncrementDecrementSubscriberCount() public {
        planRegistry.incrementSubscriberCount(PLAN_A);
        planRegistry.incrementSubscriberCount(PLAN_A);
        planRegistry.incrementSubscriberCount(PLAN_A);

        assertEq(planRegistry.planSubscriberCount(PLAN_A), 3);

        planRegistry.decrementSubscriberCount(PLAN_A);
        assertEq(planRegistry.planSubscriberCount(PLAN_A), 2);
    }

    function test_AddRevenue() public {
        planRegistry.addRevenue(PLAN_A, 1000e6);
        planRegistry.addRevenue(PLAN_A, 500e6);

        assertEq(planRegistry.planTotalRevenue(PLAN_A), 1500e6);
    }
}
