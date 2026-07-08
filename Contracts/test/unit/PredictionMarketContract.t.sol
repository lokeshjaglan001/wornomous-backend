// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {IEntryPoint} from "@account-abstraction/contracts/interfaces/IEntryPoint.sol";

import {WORNOMOUSStage2Stack} from "../util/WORNOMOUSStage2Deployer.sol";
import {PredictionMarketContract} from "../../src/core/PredictionMarketContract.sol";
import {OracleAdapterContract} from "../../src/core/OracleAdapterContract.sol";
import {SettlementContract} from "../../src/core/SettlementContract.sol";
import {MockOracleProvider} from "../mocks/MockOracleProvider.sol";
import {MockEntryPoint} from "../mocks/MockEntryPoint.sol";
import {MockERC20} from "../mocks/MockERC20.sol";

contract PredictionMarketContractTest is Test {
    WORNOMOUSStage2Stack stack;
    PredictionMarketContract pm;
    OracleAdapterContract oa;
    SettlementContract settlement;
    MockOracleProvider provider;
    MockERC20 collateral;

    address admin = makeAddr("admin");
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address creator = makeAddr("creator");

    bytes32 constant MKT = keccak256("MARKET-1");
    uint256 constant B = 100e18; // liquidity param

    function setUp() public {
        stack = new WORNOMOUSStage2Stack();
        stack.deployStage2(admin, IEntryPoint(address(new MockEntryPoint())));
        pm = stack.predictionMarket();
        oa = stack.oracleAdapter();
        settlement = stack.settlement();

        collateral = new MockERC20("Collateral", "COL", 18);
        provider = new MockOracleProvider(address(oa));

        vm.prank(admin);
        oa.setOracleSource(MKT, address(provider));
    }

    function _params(uint8 n, uint256 deadline) internal view returns (PredictionMarketContract.MarketParams memory) {
        return PredictionMarketContract.MarketParams({
            numOutcomes: n,
            liquidityParam: B,
            fundingTime: 0,
            openTime: block.timestamp,
            closeTime: deadline,
            resolveTime: deadline,
            resolutionTimeout: 2 days,
            collateralToken: bytes32(uint256(uint160(address(collateral))))
        });
    }

    function _createMarket() internal {
        uint256 seed = 1_000e18; // generous; actual seed C(0) is pulled
        collateral.mint(creator, seed);
        vm.startPrank(creator);
        collateral.approve(address(pm), seed);
        pm.createMarket(MKT, _params(2, block.timestamp + 1 days), address(stack.pricingModule()));
        vm.stopPrank();
    }

    function _buy(address who, uint8 outcome, uint256 shares) internal returns (uint256 got) {
        collateral.mint(who, 10_000e18);
        vm.startPrank(who);
        collateral.approve(address(pm), 10_000e18);
        got = pm.buy(MKT, outcome, shares);
        vm.stopPrank();
    }

    function test_CreateMarket_RevertsDuplicate() public {
        _createMarket();
        address pmod = address(stack.pricingModule());
        collateral.mint(creator, 1_000e18);
        vm.startPrank(creator);
        collateral.approve(address(pm), 1_000e18);
        PredictionMarketContract.MarketParams memory p = _params(2, block.timestamp + 1 days);
        vm.expectRevert();
        pm.createMarket(MKT, p, pmod);
        vm.stopPrank();
    }

    function test_CreateMarket_RevertsTooFewOutcomes() public {
        address pmod = address(stack.pricingModule());
        PredictionMarketContract.MarketParams memory p = _params(1, block.timestamp + 1 days);
        vm.startPrank(creator);
        vm.expectRevert();
        pm.createMarket(keccak256("bad"), p, pmod);
        vm.stopPrank();
    }

    function test_Buy_MovesCollateralUpdatesQuantitiesMintsShares() public {
        _createMarket();
        uint256 pmBalBefore = collateral.balanceOf(address(pm));
        uint256 shares = _buy(alice, 0, 50e18);

        assertEq(shares, 50e18);
        assertEq(pm.shares(MKT, 0, alice), 50e18);
        uint256[] memory q = pm.getQuantities(MKT);
        assertEq(q[0], 50e18);
        assertGt(collateral.balanceOf(address(pm)), pmBalBefore); // cost added to pool
    }

    function test_Sell_ReversesBuy() public {
        _createMarket();
        _buy(alice, 0, 50e18);
        uint256 balBefore = collateral.balanceOf(alice);
        vm.prank(alice);
        uint256 out = pm.sell(MKT, 0, 50e18);
        assertGt(out, 0);
        assertEq(collateral.balanceOf(alice), balBefore + out);
        assertEq(pm.shares(MKT, 0, alice), 0);
    }

    function test_Buy_RevertsAfterDeadline() public {
        _createMarket();
        vm.warp(block.timestamp + 2 days); // past tradingDeadline
        collateral.mint(alice, 1_000e18);
        vm.startPrank(alice);
        collateral.approve(address(pm), 1_000e18);
        vm.expectRevert();
        pm.buy(MKT, 0, 10e18);
        vm.stopPrank();
    }

    function test_ResolveMarket_OnlyOracleAdapter() public {
        _createMarket();
        vm.prank(alice);
        vm.expectRevert();
        pm.resolveMarket(MKT, 0);
    }

    function test_FullLifecycle_WinnersClaimLosersZero() public {
        _createMarket();
        _buy(alice, 0, 100e18); // alice bets outcome 0
        _buy(bob, 1, 40e18); // bob bets outcome 1

        // Close trading, request resolution, provider delivers outcome 0 as winner.
        vm.warp(block.timestamp + 1 days + 1);
        pm.requestResolution(MKT, "");
        provider.pushResult(MKT, 0);

        assertEq(pm.getMarketStatus(MKT), uint8(PredictionMarketContract.Status.Resolved)); // 5

        // Alice (winner) can claim; Bob (loser) has zero.
        uint256 aliceClaimable = settlement.getClaimable(alice, MKT);
        assertGt(aliceClaimable, 0);
        assertEq(settlement.getClaimable(bob, MKT), 0);

        vm.prank(alice);
        settlement.claim(MKT);
        assertEq(collateral.balanceOf(alice) > 0, true);
    }

    function testFuzz_Buy_PriceMonotonicallyIncreasesWithDemand(uint256 amount) public {
        _createMarket();
        amount = bound(amount, 1e18, 20e18);
        uint256 pBefore = pm.getPrice(MKT, 0);
        _buy(alice, 0, amount);
        uint256 pAfter = pm.getPrice(MKT, 0);
        assertGe(pAfter, pBefore); // buying outcome 0 never lowers its price
    }
}
