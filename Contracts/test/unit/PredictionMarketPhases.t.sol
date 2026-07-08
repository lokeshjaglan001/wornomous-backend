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

/// @notice Covers the phase lifecycle (Funding -> Open -> Closed -> Resolved), the funding-window
///         addLiquidity (grows b, tracks LP shares), phase gates, and the LP-residual payout model.
contract PredictionMarketPhasesTest is Test {
    WORNOMOUSStage2Stack stack;
    PredictionMarketContract pm;
    OracleAdapterContract oa;
    SettlementContract settlement;
    MockOracleProvider provider;
    MockERC20 collateral;

    address admin = makeAddr("admin");
    address creator = makeAddr("creator");
    address lp = makeAddr("lp");
    address alice = makeAddr("alice");

    bytes32 constant MKT = keccak256("PHASE-MKT");
    uint256 constant B = 100e18;

    uint256 fundingT;
    uint256 openT;
    uint256 closeT;
    uint256 resolveT;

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

        fundingT = block.timestamp;
        openT = block.timestamp + 1 hours; // funding window: [now, +1h)
        closeT = block.timestamp + 2 hours;
        resolveT = block.timestamp + 3 hours;
    }

    function _params() internal view returns (PredictionMarketContract.MarketParams memory) {
        return PredictionMarketContract.MarketParams({
            numOutcomes: 2,
            liquidityParam: B,
            fundingTime: fundingT,
            openTime: openT,
            closeTime: closeT,
            resolveTime: resolveT,
            resolutionTimeout: 2 days,
            collateralToken: bytes32(uint256(uint160(address(collateral))))
        });
    }

    function _create() internal {
        collateral.mint(creator, 10_000e18);
        vm.startPrank(creator);
        collateral.approve(address(pm), type(uint256).max);
        pm.createMarket(MKT, _params(), address(stack.pricingModule()));
        vm.stopPrank();
    }

    function _liq() internal view returns (uint256 liq) {
        (, liq,,,,,,,,,,,) = pm.markets(MKT);
    }

    function test_CreatedInFundingPhase() public {
        _create();
        assertEq(pm.getMarketStatus(MKT), uint8(PredictionMarketContract.Status.Funding));
    }

    function test_AddLiquidity_GrowsB_AndTracksLpShares() public {
        _create();
        uint256 bBefore = _liq();
        uint256 add = 40e18;

        collateral.mint(lp, add);
        vm.startPrank(lp);
        collateral.approve(address(pm), add);
        pm.addLiquidity(MKT, add);
        vm.stopPrank();

        assertEq(pm.lpShares(MKT, lp), add, "lp shares tracked 1:1");
        assertGt(_liq(), bBefore, "b grew");
        // Still no trades (q=0), so held pool must equal the total collateral deposited by LPs.
        assertEq(collateral.balanceOf(address(pm)), pm.lpShares(MKT, creator) + add, "pool == LP collateral");
    }

    function test_Buy_RevertsDuringFunding() public {
        _create();
        collateral.mint(alice, 1_000e18);
        vm.startPrank(alice);
        collateral.approve(address(pm), type(uint256).max);
        vm.expectRevert(); // trading not open yet
        pm.buy(MKT, 0, 10e18);
        vm.stopPrank();
    }

    function test_AddLiquidity_RevertsAfterOpen() public {
        _create();
        vm.warp(openT + 1);
        collateral.mint(lp, 10e18);
        vm.startPrank(lp);
        collateral.approve(address(pm), 10e18);
        vm.expectRevert(); // funding window closed
        pm.addLiquidity(MKT, 10e18);
        vm.stopPrank();
    }

    function test_SyncPhase_AdvancesFundingToOpenToClosed() public {
        _create();
        vm.warp(openT + 1);
        pm.syncPhase(MKT);
        assertEq(pm.getMarketStatus(MKT), uint8(PredictionMarketContract.Status.Open));
        vm.warp(closeT + 1);
        pm.syncPhase(MKT);
        assertEq(pm.getMarketStatus(MKT), uint8(PredictionMarketContract.Status.Closed));
    }

    function test_LpResidual_PaidToLpsAtResolution() public {
        _create();
        uint256 creatorSeed = pm.lpShares(MKT, creator);

        // LP tops up during funding.
        uint256 add = 40e18;
        collateral.mint(lp, add);
        vm.startPrank(lp);
        collateral.approve(address(pm), add);
        pm.addLiquidity(MKT, add);
        vm.stopPrank();

        // Trading opens; alice buys the eventual winner.
        vm.warp(openT + 1);
        collateral.mint(alice, 10_000e18);
        vm.startPrank(alice);
        collateral.approve(address(pm), type(uint256).max);
        pm.buy(MKT, 0, 100e18);
        vm.stopPrank();

        // Close + resolve outcome 0.
        vm.warp(closeT + 1);
        pm.requestResolution(MKT, "");
        provider.pushResult(MKT, 0);

        // Winner gets $1 per winning share.
        assertEq(settlement.getClaimable(alice, MKT), 100e18, "winner paid 1:1");
        // Both LPs receive a positive residual, split pro-rata to contribution.
        uint256 creatorRes = settlement.getClaimable(creator, MKT);
        uint256 lpRes = settlement.getClaimable(lp, MKT);
        assertGt(creatorRes, 0, "creator LP residual");
        assertGt(lpRes, 0, "lp residual");
        // Creator seeded more than the LP, so earns the larger residual share.
        assertGt(creatorSeed, add);
        assertGt(creatorRes, lpRes, "residual pro-rata to LP contribution");
    }
}
