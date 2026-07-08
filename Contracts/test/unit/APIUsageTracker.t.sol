// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {AccessControlContract} from "../../src/core/AccessControlContract.sol";
import {SubscriptionContract} from "../../src/core/SubscriptionContract.sol";
import {APIUsageTracker} from "../../src/core/APIUsageTracker.sol";
import {SettlementContract} from "../../src/core/SettlementContract.sol";
import {FeeCollector} from "../../src/core/FeeCollector.sol";
import {TreasuryContract} from "../../src/core/TreasuryContract.sol";
import {Registry} from "../../src/core/Registry.sol";
import {MockERC20} from "../mocks/MockERC20.sol";
import {ISubscriptionModule} from "../../src/interfaces/ISubscriptionModule.sol";
import {IAPIUsageTracker} from "../../src/interfaces/IAPIUsageTracker.sol";

contract APIUsageTrackerTest is Test {
    AccessControlContract acl;
    SubscriptionContract subscription;
    APIUsageTracker tracker;
    SettlementContract settlement;
    FeeCollector feeCollector;
    TreasuryContract treasury;
    Registry registry;
    MockERC20 paymentToken;

    address admin = makeAddr("admin");
    address subscriber1 = makeAddr("subscriber1");
    address subscriber2 = makeAddr("subscriber2");

    bytes32 FREE_TIER = keccak256("FREE_TIER");
    bytes32 STANDARD_TIER = keccak256("STANDARD_TIER");
    bytes32 ENTERPRISE_TIER = keccak256("ENTERPRISE_TIER");

    bytes32 MODULE_API = keccak256("API");
    bytes32 MODULE_DATA = keccak256("DATA");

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

        // Deploy API usage tracker
        tracker = APIUsageTracker(
            address(
                new ERC1967Proxy(
                    address(new APIUsageTracker()),
                    abi.encodeCall(APIUsageTracker.initialize, (address(acl), address(subscription)))
                )
            )
        );

        // Fund subscribers
        paymentToken.mint(subscriber1, 1_000_000e6);
        paymentToken.mint(subscriber2, 1_000_000e6);

        vm.prank(subscriber1);
        paymentToken.approve(address(subscription), type(uint256).max);
        vm.prank(subscriber2);
        paymentToken.approve(address(subscription), type(uint256).max);

        // Grant roles
        bytes32 execRole = acl.EXECUTOR_ROLE();
        vm.prank(admin);
        acl.grantRole(execRole, address(subscription));

        // Set high rate limits so tests aren't rate-limited
        vm.prank(admin);
        tracker.setRateLimitConfig(10_000, 1_000_000);
        vm.prank(admin);
        tracker.setBurstConfig(10_000, 60);
    }

    // ---------------------------------------------------------------------
    // Basic tracking tests
    // ---------------------------------------------------------------------
    function test_TrackCallFreeTier() public {
        vm.prank(subscriber1);
        bytes32 subId = subscription.subscribe(FREE_TIER);

        bool allowed = tracker.trackCall(subscriber1, subId, MODULE_API);
        assertTrue(allowed);

        // Usage should be recorded in subscription
        ISubscriptionModule.Subscription memory sub = subscription.getSubscription(subId);
        assertEq(sub.callsUsedInCycle, 1);
    }

    function test_TrackCallStandardTier() public {
        vm.prank(subscriber1);
        bytes32 subId = subscription.subscribe(STANDARD_TIER);

        bool allowed = tracker.trackCall(subscriber1, subId, MODULE_API);
        assertTrue(allowed);

        ISubscriptionModule.Subscription memory sub = subscription.getSubscription(subId);
        assertEq(sub.callsUsedInCycle, 1);
    }

    function test_TrackCallEnterpriseTier() public {
        vm.prank(subscriber1);
        bytes32 subId = subscription.subscribe(ENTERPRISE_TIER);

        bool allowed = tracker.trackCall(subscriber1, subId, MODULE_API);
        assertTrue(allowed);

        ISubscriptionModule.Subscription memory sub = subscription.getSubscription(subId);
        assertEq(sub.callsUsedInCycle, 1);
    }

    function test_TrackCallCancelledSubscription() public {
        vm.startPrank(subscriber1);
        bytes32 subId = subscription.subscribe(FREE_TIER);
        subscription.cancelSubscription(subId);
        vm.stopPrank();

        bool allowed = tracker.trackCall(subscriber1, subId, MODULE_API);
        assertFalse(allowed);
    }

    function test_TrackCallQuotaExhausted() public {
        vm.startPrank(subscriber1);
        bytes32 subId = subscription.subscribe(FREE_TIER);

        // Use up all 1000 free calls
        for (uint256 i; i < 1000; ++i) {
            tracker.trackCall(subscriber1, subId, MODULE_API);
        }

        // 1001st call should be rejected
        bool allowed = tracker.trackCall(subscriber1, subId, MODULE_API);
        assertFalse(allowed);
        vm.stopPrank();
    }

    // ---------------------------------------------------------------------
    // Rate limiting tests
    // ---------------------------------------------------------------------
    function _setLowRateLimits() internal {
        vm.startPrank(admin);
        tracker.setRateLimitConfig(100, 2000);
        tracker.setBurstConfig(200, 10); // burst > per-second so per-second is the binding constraint
        vm.stopPrank();
    }

    function test_RateLimitPerSecond() public {
        _setLowRateLimits();
        vm.prank(subscriber1);
        bytes32 subId = subscription.subscribe(FREE_TIER);

        // Fill up the second window (limit: 100)
        for (uint256 i; i < 100; ++i) {
            tracker.trackCall(subscriber1, subId, MODULE_API);
        }

        // Next call in same second should be rate limited
        bool allowed = tracker.trackCall(subscriber1, subId, MODULE_API);
        assertFalse(allowed);
    }

    function test_RateLimitResetsAfterSecond() public {
        _setLowRateLimits();
        vm.prank(subscriber1);
        bytes32 subId = subscription.subscribe(FREE_TIER);

        // Fill up the second window
        for (uint256 i; i < 100; ++i) {
            tracker.trackCall(subscriber1, subId, MODULE_API);
        }

        // Warp to next second
        vm.warp(block.timestamp + 1);

        // Should be allowed again
        bool allowed = tracker.trackCall(subscriber1, subId, MODULE_API);
        assertTrue(allowed);
    }

    function test_RateLimitPerMinute() public {
        _setLowRateLimits();
        vm.prank(subscriber1);
        bytes32 subId = subscription.subscribe(FREE_TIER);

        // Fill minute window (limit: 2000), warp each 100 calls to stay under per-second limit
        for (uint256 i; i < 2000; ++i) {
            if (i > 0 && i % 100 == 0) {
                vm.warp(block.timestamp + 1);
            }
            tracker.trackCall(subscriber1, subId, MODULE_API);
        }

        // Next call should be rate limited by per-minute window
        vm.warp(block.timestamp + 1);
        bool allowed = tracker.trackCall(subscriber1, subId, MODULE_API);
        assertFalse(allowed);
    }

    function test_RateLimitResetsAfterMinute() public {
        _setLowRateLimits();
        vm.prank(subscriber1);
        bytes32 subId = subscription.subscribe(FREE_TIER);

        // Fill minute window
        for (uint256 i; i < 2000; ++i) {
            if (i > 0 && i % 100 == 0) {
                vm.warp(block.timestamp + 1);
            }
            tracker.trackCall(subscriber1, subId, MODULE_API);
        }

        // Warp past the minute window
        vm.warp(block.timestamp + 60);

        bool allowed = tracker.trackCall(subscriber1, subId, MODULE_API);
        assertTrue(allowed);
    }

    function test_BurstLimit() public {
        _setLowRateLimits();
        // Override burst to 50 for this test
        vm.startPrank(admin);
        tracker.setBurstConfig(50, 10);
        vm.stopPrank();

        vm.prank(subscriber1);
        bytes32 subId = subscription.subscribe(FREE_TIER);

        // Burst limit: 50 calls in 10 seconds
        for (uint256 i; i < 50; ++i) {
            tracker.trackCall(subscriber1, subId, MODULE_API);
        }

        // Should be rate limited by burst
        bool allowed = tracker.trackCall(subscriber1, subId, MODULE_API);
        assertFalse(allowed);
    }

    function test_BurstResetsAfterWindow() public {
        _setLowRateLimits();
        vm.prank(subscriber1);
        bytes32 subId = subscription.subscribe(FREE_TIER);

        // Fill burst window
        for (uint256 i; i < 50; ++i) {
            tracker.trackCall(subscriber1, subId, MODULE_API);
        }

        // Warp past burst window (10 seconds)
        vm.warp(block.timestamp + 11);

        bool allowed = tracker.trackCall(subscriber1, subId, MODULE_API);
        assertTrue(allowed);
    }

    // ---------------------------------------------------------------------
    // Batch tracking tests
    // ---------------------------------------------------------------------
    function test_TrackCallBatch() public {
        vm.prank(subscriber1);
        bytes32 subId = subscription.subscribe(FREE_TIER);

        uint256 allowed = tracker.trackCallBatch(subscriber1, subId, 100, MODULE_API);
        assertEq(allowed, 100);

        ISubscriptionModule.Subscription memory sub = subscription.getSubscription(subId);
        assertEq(sub.callsUsedInCycle, 100);
    }

    function test_TrackCallBatchPartialAllowance() public {
        vm.prank(subscriber1);
        bytes32 subId = subscription.subscribe(FREE_TIER);

        // Request 1000 but only 1000 available
        uint256 allowed = tracker.trackCallBatch(subscriber1, subId, 1000, MODULE_API);
        assertEq(allowed, 1000);

        // Next batch of 100 should only allow 0 (quota exhausted)
        uint256 allowed2 = tracker.trackCallBatch(subscriber1, subId, 100, MODULE_API);
        assertEq(allowed2, 0);
    }

    function test_TrackCallBatchRespectsRateLimit() public {
        _setLowRateLimits();
        vm.prank(subscriber1);
        bytes32 subId = subscription.subscribe(FREE_TIER);

        // Fill rate limit (100/sec)
        for (uint256 i; i < 100; ++i) {
            tracker.trackCall(subscriber1, subId, MODULE_API);
        }

        // Batch should be limited by rate
        uint256 allowed = tracker.trackCallBatch(subscriber1, subId, 50, MODULE_API);
        assertEq(allowed, 0); // Rate limited
    }

    // ---------------------------------------------------------------------
    // Check allowance tests
    // ---------------------------------------------------------------------
    function test_CheckAllowance() public {
        vm.prank(subscriber1);
        bytes32 subId = subscription.subscribe(FREE_TIER);

        (bool allowed, uint256 remaining) = tracker.checkAllowance(subscriber1, subId);
        assertTrue(allowed);
        assertEq(remaining, 1000);
    }

    function test_CheckAllowanceAfterUsage() public {
        vm.prank(subscriber1);
        bytes32 subId = subscription.subscribe(FREE_TIER);

        tracker.trackCall(subscriber1, subId, MODULE_API);

        (bool allowed, uint256 remaining) = tracker.checkAllowance(subscriber1, subId);
        assertTrue(allowed);
        assertEq(remaining, 999);
    }

    function test_CheckAllowanceCancelled() public {
        vm.startPrank(subscriber1);
        bytes32 subId = subscription.subscribe(FREE_TIER);
        subscription.cancelSubscription(subId);
        vm.stopPrank();

        (bool allowed, ) = tracker.checkAllowance(subscriber1, subId);
        assertFalse(allowed);
    }

    // ---------------------------------------------------------------------
    // Admin config tests
    // ---------------------------------------------------------------------
    function test_SetRateLimitConfig() public {
        vm.prank(admin);
        tracker.setRateLimitConfig(200, 5000);

        IAPIUsageTracker.RateLimitConfig memory config = tracker.getRateLimitConfig();
        assertEq(config.maxCallsPerSecond, 200);
        assertEq(config.maxCallsPerMinute, 5000);
    }

    function test_SetBurstConfig() public {
        vm.prank(admin);
        tracker.setBurstConfig(100, 30);

        IAPIUsageTracker.RateLimitConfig memory config = tracker.getRateLimitConfig();
        assertEq(config.burstLimit, 100);
        assertEq(config.burstWindowSeconds, 30);
    }

    function test_NonAdminCannotSetRateLimit() public {
        vm.prank(subscriber1);
        vm.expectRevert();
        tracker.setRateLimitConfig(200, 5000);
    }

    function test_PauseUnpause() public {
        vm.startPrank(admin);
        tracker.pause();

        vm.startPrank(subscriber1);
        bytes32 subId = subscription.subscribe(FREE_TIER);

        bool allowed = tracker.trackCall(subscriber1, subId, MODULE_API);
        assertFalse(allowed);
        vm.stopPrank();

        vm.startPrank(admin);
        tracker.unpause();
        vm.stopPrank();

        vm.startPrank(subscriber1);
        allowed = tracker.trackCall(subscriber1, subId, MODULE_API);
        assertTrue(allowed);
        vm.stopPrank();
    }

    function test_SetSubscriptionContract() public {
        address newSub = makeAddr("newSub");
        vm.prank(admin);
        tracker.setSubscriptionContract(newSub);
        assertEq(tracker.subscriptionContract(), newSub);
    }

    // ---------------------------------------------------------------------
    // Module tracking tests
    // ---------------------------------------------------------------------
    function test_ModuleCallCount() public {
        vm.prank(subscriber1);
        bytes32 subId = subscription.subscribe(FREE_TIER);

        tracker.trackCall(subscriber1, subId, MODULE_API);
        tracker.trackCall(subscriber1, subId, MODULE_API);
        tracker.trackCall(subscriber1, subId, MODULE_DATA);

        assertEq(tracker.moduleCallCount(MODULE_API), 2);
        assertEq(tracker.moduleCallCount(MODULE_DATA), 1);
    }

    // ---------------------------------------------------------------------
    // Usage snapshot tests
    // ---------------------------------------------------------------------
    function test_UsageSnapshot() public {
        vm.prank(subscriber1);
        bytes32 subId = subscription.subscribe(FREE_TIER);

        tracker.trackCall(subscriber1, subId, MODULE_API);
        tracker.trackCall(subscriber1, subId, MODULE_API);

        IAPIUsageTracker.UsageSnapshot memory snap = tracker.getUsageSnapshot(subscriber1, subId);
        assertEq(snap.callsThisCycle, 2);
        assertEq(snap.lastCallTimestamp, block.timestamp);
    }

    // ---------------------------------------------------------------------
    // Current rate tests
    // ---------------------------------------------------------------------
    function test_GetCurrentRate() public {
        vm.prank(subscriber1);
        bytes32 subId = subscription.subscribe(FREE_TIER);

        for (uint256 i; i < 50; ++i) {
            tracker.trackCall(subscriber1, subId, MODULE_API);
        }

        (uint256 perSecond, uint256 perMinute) = tracker.getCurrentRate(subscriber1);
        assertEq(perSecond, 50);
        assertEq(perMinute, 50);
    }

    function test_IsRateLimited() public {
        _setLowRateLimits();
        vm.prank(subscriber1);
        bytes32 subId = subscription.subscribe(FREE_TIER);

        assertFalse(tracker.isRateLimited(subscriber1));

        // Fill second window (limit: 100)
        for (uint256 i; i < 100; ++i) {
            tracker.trackCall(subscriber1, subId, MODULE_API);
        }

        assertTrue(tracker.isRateLimited(subscriber1));
    }

    // ---------------------------------------------------------------------
    // Multiple subscribers isolation
    // ---------------------------------------------------------------------
    function test_MultipleSubscribersIsolated() public {
        vm.startPrank(subscriber1);
        bytes32 sub1 = subscription.subscribe(FREE_TIER);
        vm.stopPrank();

        vm.startPrank(subscriber2);
        bytes32 sub2 = subscription.subscribe(FREE_TIER);
        vm.stopPrank();

        // Subscriber 1 uses some calls
        for (uint256 i; i < 500; ++i) {
            tracker.trackCall(subscriber1, sub1, MODULE_API);
        }

        // Subscriber 2 should have full quota
        (bool allowed, uint256 remaining) = tracker.checkAllowance(subscriber2, sub2);
        assertTrue(allowed);
        assertEq(remaining, 1000); // Unaffected by subscriber 1

        // Subscriber 1 should have reduced quota
        (allowed, remaining) = tracker.checkAllowance(subscriber1, sub1);
        assertTrue(allowed);
        assertEq(remaining, 500);
    }

    // ---------------------------------------------------------------------
    // Enterprise tier with overage
    // ---------------------------------------------------------------------
    function test_EnterpriseOverageTracking() public {
        vm.prank(subscriber1);
        bytes32 subId = subscription.subscribe(ENTERPRISE_TIER);

        // Make many calls
        for (uint256 i; i < 100; ++i) {
            tracker.trackCall(subscriber1, subId, MODULE_API);
        }

        // Check overage
        (uint256 overageCalls, uint256 overageCost) = tracker.getOverageAmount(subscriber1, subId);
        assertTrue(overageCalls > 0);
        assertTrue(overageCost > 0);
        // $0.002 per call * 100 calls = $0.20 = 200_000 in USDC (6 decimals)
        assertEq(overageCost, 100 * 2_000);
    }
}
