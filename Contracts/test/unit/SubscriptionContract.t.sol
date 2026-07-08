// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {AccessControlContract} from "../../src/core/AccessControlContract.sol";
import {SubscriptionContract} from "../../src/core/SubscriptionContract.sol";
import {SettlementContract} from "../../src/core/SettlementContract.sol";
import {FeeCollector} from "../../src/core/FeeCollector.sol";
import {TreasuryContract} from "../../src/core/TreasuryContract.sol";
import {Registry} from "../../src/core/Registry.sol";
import {MockERC20} from "../mocks/MockERC20.sol";
import {ISubscriptionModule} from "../../src/interfaces/ISubscriptionModule.sol";

contract SubscriptionContractTest is Test {
    AccessControlContract acl;
    SubscriptionContract subscription;
    SettlementContract settlement;
    FeeCollector feeCollector;
    TreasuryContract treasury;
    Registry registry;
    MockERC20 paymentToken;

    address admin = makeAddr("admin");
    address subscriber1 = makeAddr("subscriber1");
    address subscriber2 = makeAddr("subscriber2");
    address treasuryAddr = makeAddr("treasuryAddr");

    bytes32 FREE_TIER = keccak256("FREE_TIER");
    bytes32 STANDARD_TIER = keccak256("STANDARD_TIER");
    bytes32 ENTERPRISE_TIER = keccak256("ENTERPRISE_TIER");
    bytes32 CUSTOM_TIER = keccak256("CUSTOM_TIER");

    function setUp() public {
        // Deploy core infrastructure
        acl = AccessControlContract(
            address(new ERC1967Proxy(address(new AccessControlContract()), abi.encodeCall(AccessControlContract.initialize, (admin))))
        );

        registry = Registry(
            address(new ERC1967Proxy(address(new Registry()), abi.encodeCall(Registry.initialize, (address(acl)))))
        );

        treasury = TreasuryContract(
            payable(
                address(
                    new ERC1967Proxy(
                        address(new TreasuryContract()),
                        abi.encodeCall(TreasuryContract.initialize, (address(acl), 0, 1))
                    )
                )
            )
        );

        feeCollector = FeeCollector(
            address(
                new ERC1967Proxy(
                    address(new FeeCollector()),
                    abi.encodeCall(FeeCollector.initialize, (address(acl), address(treasury)))
                )
            )
        );

        settlement = SettlementContract(
            address(new ERC1967Proxy(address(new SettlementContract()), abi.encodeCall(SettlementContract.initialize, (address(acl)))))
        );

        paymentToken = new MockERC20("USD Coin", "USDC", 6);

        // Deploy subscription contract
        subscription = SubscriptionContract(
            address(
                new ERC1967Proxy(
                    address(new SubscriptionContract()),
                    abi.encodeCall(
                        SubscriptionContract.initialize,
                        (address(acl), address(paymentToken), address(settlement), address(feeCollector))
                    )
                )
            )
        );

        // Fund subscribers with payment tokens
        paymentToken.mint(subscriber1, 1_000_000e6); // $1M USDC
        paymentToken.mint(subscriber2, 1_000_000e6);

        // Approve subscription contract to spend payment tokens
        vm.prank(subscriber1);
        paymentToken.approve(address(subscription), type(uint256).max);
        vm.prank(subscriber2);
        paymentToken.approve(address(subscription), type(uint256).max);

        // Grant executor role to subscription contract for settlement
        bytes32 execRole = acl.EXECUTOR_ROLE();
        vm.prank(admin);
        acl.grantRole(execRole, address(subscription));
    }

    // ---------------------------------------------------------------------
    // Plan management tests
    // ---------------------------------------------------------------------
    function test_PlanCreation() public {
        // Default plans should exist
        ISubscriptionModule.Plan memory freePlan = subscription.getPlan(FREE_TIER);
        assertEq(freePlan.name, "Free");
        assertEq(uint8(freePlan.tier), uint8(ISubscriptionModule.PlanTier.Free));
        assertEq(freePlan.monthlyPrice, 0);
        assertEq(freePlan.includedCalls, 1000);
        assertEq(freePlan.perCallCost, 0);
        assertTrue(freePlan.active);

        ISubscriptionModule.Plan memory standardPlan = subscription.getPlan(STANDARD_TIER);
        assertEq(standardPlan.name, "Standard");
        assertEq(uint8(standardPlan.tier), uint8(ISubscriptionModule.PlanTier.Standard));
        assertEq(standardPlan.monthlyPrice, 300 * 1e6);
        assertEq(standardPlan.includedCalls, 100_000);
        assertTrue(standardPlan.active);

        ISubscriptionModule.Plan memory enterprisePlan = subscription.getPlan(ENTERPRISE_TIER);
        assertEq(enterprisePlan.name, "Enterprise");
        assertEq(uint8(enterprisePlan.tier), uint8(ISubscriptionModule.PlanTier.Enterprise));
        assertEq(enterprisePlan.monthlyPrice, 800 * 1e6);
        assertEq(enterprisePlan.includedCalls, 0); // unlimited
        assertEq(enterprisePlan.perCallCost, 2_000); // $0.002
        assertTrue(enterprisePlan.active);
    }

    function test_AdminCanCreateCustomPlan() public {
        vm.prank(admin);
        subscription.createPlan(CUSTOM_TIER, "Custom", ISubscriptionModule.PlanTier.Standard, 500e6, 50_000, 0);

        ISubscriptionModule.Plan memory plan = subscription.getPlan(CUSTOM_TIER);
        assertEq(plan.name, "Custom");
        assertEq(plan.monthlyPrice, 500e6);
        assertEq(plan.includedCalls, 50_000);
        assertTrue(plan.active);
    }

    function test_NonAdminCannotCreatePlan() public {
        vm.prank(subscriber1);
        vm.expectRevert();
        subscription.createPlan(CUSTOM_TIER, "Custom", ISubscriptionModule.PlanTier.Standard, 500e6, 50_000, 0);
    }

    function test_AdminCanUpdatePlan() public {
        vm.prank(admin);
        subscription.updatePlan(STANDARD_TIER, 400e6, 150_000, 0);

        ISubscriptionModule.Plan memory plan = subscription.getPlan(STANDARD_TIER);
        assertEq(plan.monthlyPrice, 400e6);
        assertEq(plan.includedCalls, 150_000);
    }

    function test_AdminCanDeactivatePlan() public {
        vm.prank(admin);
        subscription.deactivatePlan(STANDARD_TIER);
        assertFalse(subscription.getPlan(STANDARD_TIER).active);
    }

    function test_CannotSubscribeToInactivePlan() public {
        vm.prank(admin);
        subscription.deactivatePlan(STANDARD_TIER);

        vm.prank(subscriber1);
        vm.expectRevert();
        subscription.subscribe(STANDARD_TIER);
    }

    // ---------------------------------------------------------------------
    // Subscription lifecycle tests
    // ---------------------------------------------------------------------
    function test_FreeTierSubscription() public {
        vm.prank(subscriber1);
        bytes32 subId = subscription.subscribe(FREE_TIER);

        ISubscriptionModule.Subscription memory sub = subscription.getSubscription(subId);
        assertEq(sub.subscriber, subscriber1);
        assertEq(uint8(sub.tier), uint8(ISubscriptionModule.PlanTier.Free));
        assertEq(uint8(sub.status), uint8(ISubscriptionModule.SubscriptionStatus.Active));
        assertEq(sub.callsUsedInCycle, 0);
        assertEq(sub.billingCycleEnd - sub.billingCycleStart, 30 days);
    }

    function test_StandardTierSubscription() public {
        vm.prank(subscriber1);
        bytes32 subId = subscription.subscribe(STANDARD_TIER);

        ISubscriptionModule.Subscription memory sub = subscription.getSubscription(subId);
        assertEq(uint8(sub.tier), uint8(ISubscriptionModule.PlanTier.Standard));
        assertEq(uint8(sub.status), uint8(ISubscriptionModule.SubscriptionStatus.Active));
        // Payment not yet made, lastPaymentTimestamp is 0
        assertEq(sub.lastPaymentTimestamp, 0);
    }

    function test_CannotHaveMultipleActiveSubscriptions() public {
        vm.startPrank(subscriber1);
        subscription.subscribe(FREE_TIER);

        vm.expectRevert();
        subscription.subscribe(STANDARD_TIER);
        vm.stopPrank();
    }

    function test_CanSubscribeAfterCancellation() public {
        vm.startPrank(subscriber1);
        bytes32 subId = subscription.subscribe(FREE_TIER);
        subscription.cancelSubscription(subId);

        // Can now subscribe to a different plan
        bytes32 newSubId = subscription.subscribe(STANDARD_TIER);
        ISubscriptionModule.Subscription memory newSub = subscription.getSubscription(newSubId);
        assertEq(uint8(newSub.tier), uint8(ISubscriptionModule.PlanTier.Standard));
        vm.stopPrank();
    }

    // ---------------------------------------------------------------------
    // Usage tracking tests
    // ---------------------------------------------------------------------
    function test_FreeTierUsageTracking() public {
        vm.prank(subscriber1);
        bytes32 subId = subscription.subscribe(FREE_TIER);

        // Record usage within quota
        subscription.recordUsage(subId, 100, keccak256("API_CALL"));

        ISubscriptionModule.Subscription memory sub = subscription.getSubscription(subId);
        assertEq(sub.callsUsedInCycle, 100);
        assertEq(sub.totalCallsLifetime, 100);

        // Check remaining
        (bool allowed, uint256 remaining) = subscription.canMakeApiCall(subId);
        assertTrue(allowed);
        assertEq(remaining, 900); // 1000 - 100
    }

    function test_FreeTierQuotaExceeded() public {
        vm.prank(subscriber1);
        bytes32 subId = subscription.subscribe(FREE_TIER);

        // Use up quota
        subscription.recordUsage(subId, 1000, keccak256("API_CALL"));

        // Try to exceed quota - should revert
        vm.expectRevert();
        subscription.recordUsage(subId, 1, keccak256("API_CALL"));
    }

    function test_StandardTierUsageTracking() public {
        vm.prank(subscriber1);
        bytes32 subId = subscription.subscribe(STANDARD_TIER);

        subscription.recordUsage(subId, 50_000, keccak256("API_CALL"));

        ISubscriptionModule.Subscription memory sub = subscription.getSubscription(subId);
        assertEq(sub.callsUsedInCycle, 50_000);

        (bool allowed, uint256 remaining) = subscription.canMakeApiCall(subId);
        assertTrue(allowed);
        assertEq(remaining, 50_000); // 100,000 - 50,000
    }

    function test_EnterpriseUnlimitedCalls() public {
        vm.prank(subscriber1);
        bytes32 subId = subscription.subscribe(ENTERPRISE_TIER);

        // Use more than any reasonable limit
        subscription.recordUsage(subId, 1_000_000, keccak256("API_CALL"));

        ISubscriptionModule.Subscription memory sub = subscription.getSubscription(subId);
        assertEq(sub.callsUsedInCycle, 1_000_000);

        // Enterprise should always have calls available
        (bool allowed, uint256 remaining) = subscription.canMakeApiCall(subId);
        assertTrue(allowed);
        assertEq(remaining, type(uint256).max); // unlimited
    }

    function test_EnterpriseOverageCharged() public {
        vm.prank(subscriber1);
        bytes32 subId = subscription.subscribe(ENTERPRISE_TIER);

        // First call - Enterprise has includedCalls=0, so all calls are overage
        subscription.recordUsage(subId, 1, keccak256("API_CALL"));
        (uint256 used, , uint256 overage) = subscription.getCurrentCycleUsage(subId);
        assertEq(used, 1);
        assertEq(overage, 1); // 1 overage call at $0.002 each

        // More calls accumulate overage
        subscription.recordUsage(subId, 1000, keccak256("API_CALL"));
        (used, , overage) = subscription.getCurrentCycleUsage(subId);
        assertEq(used, 1001);
        assertEq(overage, 1001); // All calls are overage for Enterprise
    }

    function test_BatchUsageRecording() public {
        vm.startPrank(subscriber1);
        bytes32 sub1 = subscription.subscribe(FREE_TIER);
        vm.stopPrank();

        vm.startPrank(subscriber2);
        bytes32 sub2 = subscription.subscribe(FREE_TIER);
        vm.stopPrank();

        bytes32[] memory subs = new bytes32[](2);
        subs[0] = sub1;
        subs[1] = sub2;
        uint256[] memory counts = new uint256[](2);
        counts[0] = 50;
        counts[1] = 75;

        subscription.recordUsageBatch(subs, counts, keccak256("BATCH"));

        assertEq(subscription.getSubscription(sub1).callsUsedInCycle, 50);
        assertEq(subscription.getSubscription(sub2).callsUsedInCycle, 75);
    }

    // ---------------------------------------------------------------------
    // Upgrade/Downgrade tests
    // ---------------------------------------------------------------------
    function test_UpgradeFromFreeToStandard() public {
        vm.startPrank(subscriber1);
        bytes32 subId = subscription.subscribe(FREE_TIER);

        subscription.upgradePlan(subId, STANDARD_TIER);

        ISubscriptionModule.Subscription memory sub = subscription.getSubscription(subId);
        assertEq(uint8(sub.tier), uint8(ISubscriptionModule.PlanTier.Standard));
        assertEq(sub.planId, STANDARD_TIER);
        // Usage should be reset
        assertEq(sub.callsUsedInCycle, 0);
        vm.stopPrank();
    }

    function test_UpgradeFromFreeToEnterprise() public {
        vm.startPrank(subscriber1);
        bytes32 subId = subscription.subscribe(FREE_TIER);

        subscription.upgradePlan(subId, ENTERPRISE_TIER);

        ISubscriptionModule.Subscription memory sub = subscription.getSubscription(subId);
        assertEq(uint8(sub.tier), uint8(ISubscriptionModule.PlanTier.Enterprise));
        vm.stopPrank();
    }

    function test_CannotDowngradeViaUpgrade() public {
        vm.startPrank(subscriber1);
        bytes32 subId = subscription.subscribe(STANDARD_TIER);

        // Free is lower tier than Standard - should revert
        vm.expectRevert();
        subscription.upgradePlan(subId, FREE_TIER);
        vm.stopPrank();
    }

    function test_DowngradeFromEnterpriseToStandard() public {
        vm.startPrank(subscriber1);
        bytes32 subId = subscription.subscribe(ENTERPRISE_TIER);

        subscription.downgradePlan(subId, STANDARD_TIER);

        ISubscriptionModule.Subscription memory sub = subscription.getSubscription(subId);
        assertEq(uint8(sub.tier), uint8(ISubscriptionModule.PlanTier.Standard));
        vm.stopPrank();
    }

    function test_CannotUpgradeViaDowngrade() public {
        vm.startPrank(subscriber1);
        bytes32 subId = subscription.subscribe(FREE_TIER);

        // Enterprise is higher tier than Free - should revert
        vm.expectRevert();
        subscription.downgradePlan(subId, ENTERPRISE_TIER);
        vm.stopPrank();
    }

    function test_NonSubscriberCannotUpgrade() public {
        vm.startPrank(subscriber1);
        bytes32 subId = subscription.subscribe(FREE_TIER);
        vm.stopPrank();

        vm.prank(subscriber2);
        vm.expectRevert();
        subscription.upgradePlan(subId, STANDARD_TIER);
    }

    // ---------------------------------------------------------------------
    // Cancellation tests
    // ---------------------------------------------------------------------
    function test_CancelSubscription() public {
        vm.startPrank(subscriber1);
        bytes32 subId = subscription.subscribe(FREE_TIER);

        subscription.cancelSubscription(subId);

        ISubscriptionModule.Subscription memory sub = subscription.getSubscription(subId);
        assertEq(uint8(sub.status), uint8(ISubscriptionModule.SubscriptionStatus.Cancelled));
        vm.stopPrank();
    }

    function test_CancelledSubscriptionCannotMakeCalls() public {
        vm.startPrank(subscriber1);
        bytes32 subId = subscription.subscribe(FREE_TIER);

        subscription.cancelSubscription(subId);

        (bool allowed, ) = subscription.canMakeApiCall(subId);
        assertFalse(allowed);
        vm.stopPrank();
    }

    function test_NonSubscriberCannotCancel() public {
        vm.startPrank(subscriber1);
        bytes32 subId = subscription.subscribe(FREE_TIER);
        vm.stopPrank();

        vm.prank(subscriber2);
        vm.expectRevert();
        subscription.cancelSubscription(subId);
    }

    function test_CannotCancelAlreadyCancelled() public {
        vm.startPrank(subscriber1);
        bytes32 subId = subscription.subscribe(FREE_TIER);

        subscription.cancelSubscription(subId);

        vm.expectRevert();
        subscription.cancelSubscription(subId);
        vm.stopPrank();
    }

    // ---------------------------------------------------------------------
    // Billing cycle tests
    // ---------------------------------------------------------------------
    function test_BillingCycleAdvance() public {
        vm.prank(subscriber1);
        bytes32 subId = subscription.subscribe(FREE_TIER);

        ISubscriptionModule.Subscription memory sub = subscription.getSubscription(subId);
        uint256 cycleEnd = sub.billingCycleEnd;

        // Warp past the billing cycle
        vm.warp(cycleEnd + 1);

        // Free tier auto-renews on next usage
        subscription.recordUsage(subId, 1, keccak256("API_CALL"));

        ISubscriptionModule.Subscription memory subAfter = subscription.getSubscription(subId);
        // New cycle should have started
        assertTrue(subAfter.billingCycleEnd > cycleEnd);
        assertEq(subAfter.callsUsedInCycle, 1); // Only the new call, old usage reset
    }

    function test_RenewalResetsUsage() public {
        vm.prank(subscriber1);
        bytes32 subId = subscription.subscribe(FREE_TIER);

        // Use some calls
        subscription.recordUsage(subId, 500, keccak256("API_CALL"));
        assertEq(subscription.getSubscription(subId).callsUsedInCycle, 500);

        // Renew
        subscription.renewSubscription(subId);

        // Usage should be reset
        assertEq(subscription.getSubscription(subId).callsUsedInCycle, 0);
    }

    // ---------------------------------------------------------------------
    // View function tests
    // ---------------------------------------------------------------------
    function test_GetActiveSubscription() public {
        vm.prank(subscriber1);
        bytes32 subId = subscription.subscribe(FREE_TIER);

        bytes32 activeSub = subscription.getActiveSubscription(subscriber1);
        assertEq(activeSub, subId);
    }

    function test_GetCurrentCycleUsage() public {
        vm.prank(subscriber1);
        bytes32 subId = subscription.subscribe(STANDARD_TIER);

        subscription.recordUsage(subId, 25_000, keccak256("API_CALL"));

        (uint256 used, uint256 included, uint256 overage) = subscription.getCurrentCycleUsage(subId);
        assertEq(used, 25_000);
        assertEq(included, 100_000);
        assertEq(overage, 0);
    }

    function test_GetOverageRate() public {
        vm.prank(subscriber1);
        bytes32 freeSub = subscription.subscribe(FREE_TIER);
        assertEq(subscription.getOverageRate(freeSub), 0);

        vm.prank(subscriber1);
        subscription.cancelSubscription(freeSub);

        vm.prank(subscriber1);
        bytes32 stdSub = subscription.subscribe(STANDARD_TIER);
        assertEq(subscription.getOverageRate(stdSub), 0);

        vm.prank(subscriber1);
        subscription.cancelSubscription(stdSub);

        vm.prank(subscriber1);
        bytes32 entSub = subscription.subscribe(ENTERPRISE_TIER);
        assertEq(subscription.getOverageRate(entSub), 2_000); // $0.002
    }

    function test_IsSubscriptionActive() public {
        vm.startPrank(subscriber1);
        bytes32 subId = subscription.subscribe(FREE_TIER);

        assertTrue(subscription.isSubscriptionActive(subId));

        subscription.cancelSubscription(subId);
        assertFalse(subscription.isSubscriptionActive(subId));
        vm.stopPrank();
    }

    // ---------------------------------------------------------------------
    // Edge cases
    // ---------------------------------------------------------------------
    function test_RecordUsageOnCancelledSubscriptionReverts() public {
        vm.startPrank(subscriber1);
        bytes32 subId = subscription.subscribe(FREE_TIER);

        subscription.cancelSubscription(subId);

        vm.expectRevert();
        subscription.recordUsage(subId, 1, keccak256("API_CALL"));
        vm.stopPrank();
    }

    function test_UpgradeResetsOverages() public {
        vm.startPrank(subscriber1);
        bytes32 subId = subscription.subscribe(ENTERPRISE_TIER);

        // Generate some overage
        subscription.recordUsage(subId, 100, keccak256("API_CALL"));

        // Downgrade to Standard (resets usage counters)
        subscription.downgradePlan(subId, STANDARD_TIER);

        ISubscriptionModule.Subscription memory sub = subscription.getSubscription(subId);
        assertEq(sub.callsUsedInCycle, 0); // Reset on plan change
        assertEq(sub.planId, STANDARD_TIER);
        vm.stopPrank();
    }

    function test_PaymentTokenIsCorrect() public {
        assertEq(subscription.paymentToken(), address(paymentToken));
    }
}
