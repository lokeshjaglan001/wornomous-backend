// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {IEntryPoint} from "@account-abstraction/contracts/interfaces/IEntryPoint.sol";

import {WORNOMOUSStage2Stack} from "../util/WORNOMOUSStage2Deployer.sol";
import {PredictionMarketContract} from "../../src/core/PredictionMarketContract.sol";
import {MockEntryPoint} from "../mocks/MockEntryPoint.sol";
import {MockERC20} from "../mocks/MockERC20.sol";

/// @notice Drives random buy/sell sequences on a live LMSR market.
contract PMHandler is Test {
    PredictionMarketContract public pm;
    MockERC20 public collateral;
    bytes32 public marketId;
    uint8 public numOutcomes;
    address[] internal actors;

    constructor(PredictionMarketContract pm_, MockERC20 col, bytes32 mkt, uint8 n) {
        pm = pm_;
        collateral = col;
        marketId = mkt;
        numOutcomes = n;
        for (uint256 i; i < 3; ++i) {
            actors.push(makeAddr(string(abi.encodePacked("pmActor", i))));
        }
    }

    function buy(uint256 actorSeed, uint256 outcomeSeed, uint256 amount) external {
        address actor = actors[actorSeed % actors.length];
        // forge-lint: disable-next-line(unsafe-typecast)
        uint8 outcome = uint8(outcomeSeed % numOutcomes);
        amount = bound(amount, 1e18, 20e18);
        collateral.mint(actor, 100_000e18);
        vm.startPrank(actor);
        collateral.approve(address(pm), type(uint256).max);
        try pm.buy(marketId, outcome, amount) {} catch {}
        vm.stopPrank();
    }

    function sell(uint256 actorSeed, uint256 outcomeSeed, uint256 shares) external {
        address actor = actors[actorSeed % actors.length];
        // forge-lint: disable-next-line(unsafe-typecast)
        uint8 outcome = uint8(outcomeSeed % numOutcomes);
        uint256 held = pm.shares(marketId, outcome, actor);
        if (held == 0) return;
        shares = bound(shares, 1, held);
        vm.prank(actor);
        try pm.sell(marketId, outcome, shares) {} catch {}
    }
}

contract PredictionMarketInvariantTest is Test {
    WORNOMOUSStage2Stack stack;
    PredictionMarketContract pm;
    MockERC20 collateral;
    PMHandler handler;

    address admin = makeAddr("admin");
    address creator = makeAddr("creator");
    bytes32 constant MKT = keccak256("INV-MARKET");
    uint8 constant N = 2;

    function setUp() public {
        stack = new WORNOMOUSStage2Stack();
        stack.deployStage2(admin, IEntryPoint(address(new MockEntryPoint())));
        pm = stack.predictionMarket();
        collateral = new MockERC20("Collateral", "COL", 18);

        // Create the market.
        collateral.mint(creator, 10_000e18);
        vm.startPrank(creator);
        collateral.approve(address(pm), 10_000e18);
        pm.createMarket(
            MKT,
            PredictionMarketContract.MarketParams({
                numOutcomes: N,
                liquidityParam: 100e18,
                fundingTime: 0,
                openTime: block.timestamp,
                closeTime: block.timestamp + 3650 days,
                resolveTime: block.timestamp + 3650 days,
                resolutionTimeout: 2 days,
                collateralToken: bytes32(uint256(uint160(address(collateral))))
            }),
            address(stack.pricingModule())
        );
        vm.stopPrank();

        handler = new PMHandler(pm, collateral, MKT, N);
        targetContract(address(handler));
    }

    /// @notice The held collateral pool must always cover the maximum possible payout (the largest
    ///         single-outcome share total). Guaranteed by LMSR: pool == C(q) >= max_i q_i.
    function invariant_TotalEscrowedNeverLessThanMaxPossiblePayout() public view {
        uint256[] memory q = pm.getQuantities(MKT);
        uint256 maxShares;
        for (uint256 i; i < q.length; ++i) {
            if (q[i] > maxShares) maxShares = q[i];
        }
        (,,,,,,,,,,, uint256 pool,) = pm.markets(MKT);
        assertGe(pool, maxShares, "pool < max payout");
        // Actual token custody also covers the accounted pool.
        assertGe(collateral.balanceOf(address(pm)), pool, "custody < pool");
    }
}
