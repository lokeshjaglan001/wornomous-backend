// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {IEntryPoint} from "@account-abstraction/contracts/interfaces/IEntryPoint.sol";

import {WORNOMOUSStage2Stack} from "../util/WORNOMOUSStage2Deployer.sol";
import {PredictionMarketContract} from "../../src/core/PredictionMarketContract.sol";
import {OracleAdapterContract} from "../../src/core/OracleAdapterContract.sol";
import {SettlementContract} from "../../src/core/SettlementContract.sol";
import {RewardsContract} from "../../src/core/RewardsContract.sol";
import {FeeCollector} from "../../src/core/FeeCollector.sol";
import {MockOracleProvider} from "../mocks/MockOracleProvider.sol";
import {MockEntryPoint} from "../mocks/MockEntryPoint.sol";
import {MockERC20} from "../mocks/MockERC20.sol";

/// @notice Branch-coverage top-ups for the Stage 2 core contracts (dispute flow, fees, oracle
///         internal-deadline path, rewards views/wrap-around).
contract Stage2ExtrasTest is Test {
    WORNOMOUSStage2Stack stack;
    PredictionMarketContract pm;
    OracleAdapterContract oa;
    SettlementContract settlement;
    RewardsContract rewards;
    FeeCollector feeCollector;
    MockOracleProvider provider;
    MockERC20 collateral;

    address admin = makeAddr("admin");
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address creator = makeAddr("creator");
    bytes32 constant MKT = keccak256("MKT-X");

    function setUp() public {
        stack = new WORNOMOUSStage2Stack();
        stack.deployStage2(admin, IEntryPoint(address(new MockEntryPoint())));
        pm = stack.predictionMarket();
        oa = stack.oracleAdapter();
        settlement = stack.settlement();
        rewards = stack.rewards();
        feeCollector = stack.feeCollector();
        collateral = new MockERC20("Col", "COL", 18);
        provider = new MockOracleProvider(address(oa));
        vm.prank(admin);
        oa.setOracleSource(MKT, address(provider));
    }

    function _create(bytes32 mkt) internal {
        collateral.mint(creator, 10_000e18);
        vm.startPrank(creator);
        collateral.approve(address(pm), 10_000e18);
        pm.createMarket(
            mkt,
            PredictionMarketContract.MarketParams({
                numOutcomes: 2,
                liquidityParam: 100e18,
                fundingTime: 0,
                openTime: block.timestamp,
                closeTime: block.timestamp + 1 days,
                resolveTime: block.timestamp + 1 days,
                resolutionTimeout: 2 days,
                collateralToken: bytes32(uint256(uint160(address(collateral))))
            }),
            address(stack.pricingModule())
        );
        vm.stopPrank();
    }

    function _buy(address who, bytes32 mkt, uint8 outcome, uint256 shares) internal {
        collateral.mint(who, 10_000e18);
        vm.startPrank(who);
        collateral.approve(address(pm), type(uint256).max);
        pm.buy(mkt, outcome, shares);
        vm.stopPrank();
    }

    // ---------------- PredictionMarket ----------------
    function test_PM_FeeCharged() public {
        bytes32 feeModule = pm.FEE_MODULE();
        vm.prank(admin);
        feeCollector.setFeeSchedule(feeModule, 100); // 1%
        _create(MKT);
        _buy(alice, MKT, 0, 50e18);
        assertGt(feeCollector.accumulatedFees(address(collateral)), 0, "fee collected");
    }

    function test_PM_DisputeFlow() public {
        _create(MKT);
        _buy(alice, MKT, 0, 100e18);
        provider.setDisputeOpen(true);

        pm.openDispute(MKT);
        assertEq(pm.getMarketStatus(MKT), uint8(PredictionMarketContract.Status.Disputed)); // 6
        assertEq(stack.escrow().getEscrowStatus(MKT), 1); // Locked

        vm.prank(admin);
        pm.closeDispute(MKT, 0);
        assertEq(pm.getMarketStatus(MKT), uint8(PredictionMarketContract.Status.Resolved)); // 5
        assertGt(settlement.getClaimable(alice, MKT), 0);
    }

    function test_PM_RequestResolutionBeforeDeadlineReverts() public {
        _create(MKT);
        vm.expectRevert();
        pm.requestResolution(MKT, "");
    }

    function test_PM_ResolveInvalidOutcomeReverts() public {
        _create(MKT);
        vm.prank(address(oa));
        vm.expectRevert();
        pm.resolveMarket(MKT, 5); // >= numOutcomes
    }

    function test_PM_NoWinnersPoolRetained() public {
        _create(MKT);
        _buy(alice, MKT, 0, 50e18); // only outcome 0 has holders
        vm.warp(block.timestamp + 1 days + 1);
        pm.requestResolution(MKT, "");
        provider.pushResult(MKT, 1); // outcome 1 wins, nobody holds it
        assertEq(pm.getMarketStatus(MKT), uint8(PredictionMarketContract.Status.Resolved)); // 5
        assertEq(settlement.getClaimable(alice, MKT), 0); // loser gets nothing (residual now goes to LPs)
    }

    function test_PM_CreateInvalidPricingModuleReverts() public {
        PredictionMarketContract.MarketParams memory p = PredictionMarketContract.MarketParams({
            numOutcomes: 2,
            liquidityParam: 100e18,
            fundingTime: 0,
            openTime: block.timestamp,
            closeTime: block.timestamp + 1 days,
            resolveTime: block.timestamp + 1 days,
            resolutionTimeout: 2 days,
            collateralToken: bytes32(uint256(uint160(address(collateral))))
        });
        vm.prank(creator);
        vm.expectRevert();
        pm.createMarket(keccak256("bad"), p, address(0x1234)); // not a contract
    }

    function test_PM_GetPrice() public {
        _create(MKT);
        assertEq(pm.getPrice(MKT, 0), 5e17); // symmetric start
    }

    // ---------------- OracleAdapter internal-deadline path ----------------
    function test_Oracle_InternalDisputeDeadline() public {
        bytes32 mkt = keccak256("custom"); // no provider registered
        vm.prank(admin);
        oa.setDisputeDeadline(mkt, block.timestamp + 1 hours);
        assertTrue(oa.isDisputeWindowOpen(mkt));
        vm.warp(block.timestamp + 2 hours);
        assertFalse(oa.isDisputeWindowOpen(mkt));
    }

    function test_Oracle_RequestNoProviderReverts() public {
        bytes32 mkt = keccak256("noprov");
        vm.prank(address(pm));
        vm.expectRevert();
        oa.requestResolution(mkt, "");
    }

    // ---------------- Rewards ----------------
    function test_Rewards_ViewsAndRate() public {
        vm.startPrank(admin);
        rewards.setRewardRate(MKT, 42);
        vm.stopPrank();
        assertEq(rewards.rewardRate(MKT), 42);

        vm.prank(address(pm));
        rewards.accrueRewards(alice, MKT, 5e18);
        assertEq(rewards.getClaimable(alice, MKT), 5e18);
        assertEq(rewards.getUserMarketCount(alice), 1);
    }

    function test_Rewards_AccrueZeroReverts() public {
        vm.prank(address(pm));
        vm.expectRevert();
        rewards.accrueRewards(alice, MKT, 0);
    }

    function test_Rewards_ZeroSetterReverts() public {
        vm.startPrank(admin);
        vm.expectRevert();
        rewards.setPredictionMarket(address(0));
        vm.expectRevert();
        rewards.setRewardToken(address(0));
        vm.stopPrank();
    }

    function test_Rewards_ClaimWrapAllowsNewAccrual() public {
        MockERC20 rwd = new MockERC20("R", "R", 18);
        vm.prank(admin);
        rewards.setRewardToken(address(rwd));
        rwd.mint(address(rewards), 1_000e18);

        vm.prank(address(pm));
        rewards.accrueRewards(alice, MKT, 10e18);
        vm.prank(alice);
        rewards.claimRewards(alice); // claims 10, cursor wraps

        vm.prank(address(pm));
        rewards.accrueRewards(alice, MKT, 7e18); // new accrual, same market
        vm.prank(alice);
        uint256 c2 = rewards.claimRewards(alice);
        assertEq(c2, 7e18);
    }
}
