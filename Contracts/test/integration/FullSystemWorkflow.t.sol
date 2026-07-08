// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {console2} from "forge-std/console2.sol";
import {IEntryPoint} from "@account-abstraction/contracts/interfaces/IEntryPoint.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {WORNOMOUSFullStack} from "../util/WORNOMOUSFullDeployer.sol";
import {RouterContract} from "../../src/core/RouterContract.sol";
import {VaultContract} from "../../src/core/VaultContract.sol";
import {PredictionMarketContract} from "../../src/core/PredictionMarketContract.sol";
import {SettlementContract} from "../../src/core/SettlementContract.sol";
import {PerpetualContract} from "../../src/derivatives/PerpetualContract.sol";
import {OptionsContract} from "../../src/derivatives/OptionsContract.sol";
import {IdentityContract} from "../../src/core/IdentityContract.sol";
import {LiquidationKeeperContract} from "../../src/core/LiquidationKeeperContract.sol";
import {RestakingAdapter} from "../../src/adapters/RestakingAdapter.sol";
import {AccessControlContract} from "../../src/core/AccessControlContract.sol";
import {OracleAdapterContract} from "../../src/core/OracleAdapterContract.sol";
import {FeeCollector} from "../../src/core/FeeCollector.sol";

import {MockAdapter} from "../mocks/MockAdapter.sol";
import {MockERC20} from "../mocks/MockERC20.sol";
import {MockOracleProvider} from "../mocks/MockOracleProvider.sol";
import {MockEntryPoint} from "../mocks/MockEntryPoint.sol";
import {IPerpMarket} from "../../src/interfaces/IPerpMarket.sol";
import {MockPerpVenue, MockPriceFeed, MockCredentialVerifier, MockEigenLayer} from "../mocks/MockStage3.sol";

/// @notice Full-system integration across all 3 stages in ONE shared deployment — catches
///         cross-stage state/permission conflicts that isolated per-stage tests cannot.
contract FullSystemWorkflowTest is Test {
    WORNOMOUSFullStack sys;
    address admin = makeAddr("admin");
    address alice = makeAddr("alice");
    address keeper = makeAddr("keeper");

    MockERC20 tokenA; // swap in / collateral
    MockERC20 tokenB; // swap out / vault asset
    MockAdapter swapAdapter;
    MockPerpVenue venue;
    MockPriceFeed priceFeed;

    // Cached to avoid the "getter call consumes vm.prank" foundry gotcha.
    AccessControlContract aclC;
    OracleAdapterContract oaC;
    FeeCollector feeC;

    bytes32 constant SWAP_PID = keccak256("SWAP_MOCK");
    bytes32 constant MKT = keccak256("FS-MARKET");

    function setUp() public {
        sys = new WORNOMOUSFullStack();
        sys.deployFullSystem(admin, IEntryPoint(address(new MockEntryPoint())));
        aclC = sys.acl();
        oaC = sys.oracleAdapter();
        feeC = sys.feeCollector();

        tokenA = new MockERC20("A", "A", 18);
        tokenB = new MockERC20("B", "B", 18);
        swapAdapter = new MockAdapter(1e18);
        venue = new MockPerpVenue();
        priceFeed = new MockPriceFeed();

        vm.startPrank(admin);
        sys.registry().registerAdapter(SWAP_PID, address(swapAdapter), 1);
        sys.registry().registerAdapter(sys.perpetual().PERP_VENUE(), address(venue), 1);
        sys.registry().registerAdapter(sys.options().PRICE_FEED(), address(priceFeed), 1);
        sys.acl().grantRole(sys.acl().AUTOMATION_ROLE(), keeper); // keeper EOA can also trigger perp if needed
        vm.stopPrank();
    }

    function test_FullSystem() public {
        _stage1();
        _stage2();
        _stage3();
        _crossStagePause();
        _crossStageFees();
        console2.log("=== Full-System Workflow (3 stages): ALL PASSED ===");
    }

    // ---------------- Stage 1 ----------------
    function _stage1() internal {
        RouterContract router = sys.router();
        tokenA.mint(alice, 1_000e18);
        vm.startPrank(alice);
        tokenA.approve(address(router), 1_000e18);
        router.executeSwap(RouterContract.SwapParams({
            protocolId: SWAP_PID,
            tokenIn: address(tokenA),
            tokenOut: address(tokenB),
            amountIn: 500e18,
            minAmountOut: 500e18,
            deadline: block.timestamp + 1,
            adapterCalldata: abi.encode(address(tokenA), address(tokenB), uint256(500e18))
        }));
        vm.stopPrank();
        assertEq(tokenB.balanceOf(alice), 500e18, "S1 swap");

        // Vault deposit.
        VaultContract vault = sys.deployVault(admin, IERC20(address(tokenB)), "V", "V");
        vm.startPrank(alice);
        tokenB.approve(address(vault), 500e18);
        uint256 shares = vault.deposit(500e18, alice);
        vm.stopPrank();
        assertGt(shares, 0, "S1 vault");
    }

    // ---------------- Stage 2 ----------------
    function _stage2() internal {
        PredictionMarketContract pm = sys.predictionMarket();
        MockOracleProvider provider = new MockOracleProvider(address(sys.oracleAdapter()));
        vm.prank(admin);
        oaC.setOracleSource(MKT, address(provider));

        tokenA.mint(alice, 10_000e18);
        vm.startPrank(alice);
        tokenA.approve(address(pm), type(uint256).max);
        pm.createMarket(MKT, PredictionMarketContract.MarketParams({
            numOutcomes: 2, liquidityParam: 100e18, fundingTime: 0, openTime: block.timestamp,
            closeTime: block.timestamp + 1 days, resolveTime: block.timestamp + 1 days,
            resolutionTimeout: 2 days, collateralToken: bytes32(uint256(uint160(address(tokenA))))
        }), address(sys.pricingModule()));
        pm.buy(MKT, 0, 100e18);
        vm.stopPrank();

        vm.warp(block.timestamp + 1 days + 1);
        pm.requestResolution(MKT, "");
        provider.pushResult(MKT, 0);
        assertEq(pm.getMarketStatus(MKT), uint8(PredictionMarketContract.Status.Resolved), "S2 resolved");
        assertGt(sys.settlement().getClaimable(alice, MKT), 0, "S2 winner");
    }

    // ---------------- Stage 3 ----------------
    function _stage3() internal {
        // Restake via RestakingAdapter (mock EigenLayer).
        MockEigenLayer eigen = new MockEigenLayer();
        RestakingAdapter restake = new RestakingAdapter(address(eigen), address(eigen), address(eigen), makeAddr("strat"), address(tokenA), address(sys.acl()));
        address operator = makeAddr("operator");
        vm.prank(admin);
        restake.setApprovedOperator(operator, true);
        tokenA.mint(alice, 100e18);
        vm.startPrank(alice);
        tokenA.approve(address(restake), 100e18);
        assertEq(restake.restake(operator, 100e18), 100e18, "S3 restake");
        vm.stopPrank();

        // Perp open (async: submit -> keeper executes) + liquidate via keeper.
        PerpetualContract perp = sys.perpetual();
        address perpMkt = makeAddr("perpMkt");
        tokenA.mint(alice, 100e18);
        vm.startPrank(alice);
        tokenA.approve(address(perp), 100e18);
        bytes32 pid = perp.openPosition(IPerpMarket.OpenOrder(perpMkt, address(tokenA), 100e18, 0, 300e18, 0, 0), 3);
        vm.stopPrank();
        venue.execute(venue.lastOrderKey(), 0); // keeper executes increase -> Open
        venue.setLiquidatable(venue.positionKey(address(perp), perpMkt, address(tokenA), true), true);
        LiquidationKeeperContract lk = sys.liquidationKeeper();
        bytes32 PERP = lk.PERP();
        vm.prank(keeper);
        lk.executeLiquidation(pid, PERP);
        venue.execute(venue.lastOrderKey(), 0); // keeper executes the decrease -> Closed
        (,,,,,,, PerpetualContract.Status st) = perp.positions(pid);
        assertEq(uint256(st), uint256(PerpetualContract.Status.Closed), "S3 perp liquidated");

        // Option write / exercise (ITM).
        OptionsContract opt = sys.options();
        tokenA.mint(alice, 100e18);
        vm.startPrank(alice);
        tokenA.approve(address(opt), 100e18);
        bytes32 oid = opt.writeOption(OptionsContract.OptionParams(address(tokenA), 100e18, block.timestamp + 1 days, 0, 100e18));
        vm.stopPrank();
        priceFeed.setPrice(address(tokenA), 140e18); // ITM, intrinsic 40
        vm.prank(alice);
        opt.exercise(oid);
        assertEq(sys.settlement().getClaimable(alice, oid), 40e18, "S3 option payout");

        // Identity attest.
        IdentityContract id = sys.identity();
        MockCredentialVerifier verifier = new MockCredentialVerifier();
        vm.prank(admin);
        id.registerVerifier(keccak256("KYC"), address(verifier));
        vm.prank(address(verifier));
        id.attestCredential(alice, keccak256("KYC"), "");
        assertTrue(id.hasCredential(alice, keccak256("KYC")), "S3 identity");
        assertEq(id.getReputationScore(alice), 100, "S3 reputation");
    }

    // ---------------- Cross-stage pause ----------------
    function _crossStagePause() internal {
        // Cache refs first — a getter external call would consume the following vm.expectRevert.
        RouterContract router = sys.router();
        PredictionMarketContract pm = sys.predictionMarket();
        PerpetualContract perp = sys.perpetual();

        vm.prank(admin);
        aclC.pauseGlobal();

        // Stage 1 blocked.
        tokenA.mint(alice, 100e18);
        vm.startPrank(alice);
        tokenA.approve(address(router), 100e18);
        RouterContract.SwapParams memory sp = RouterContract.SwapParams({
            protocolId: SWAP_PID, tokenIn: address(tokenA), tokenOut: address(tokenB), amountIn: 50e18,
            minAmountOut: 50e18, deadline: block.timestamp + 1, adapterCalldata: abi.encode(address(tokenA), address(tokenB), uint256(50e18))
        });
        vm.expectRevert();
        router.executeSwap(sp);
        vm.stopPrank();

        // Stage 2 blocked.
        vm.prank(alice);
        vm.expectRevert();
        pm.buy(MKT, 0, 1e18);

        // Stage 3 blocked.
        tokenA.mint(alice, 10e18);
        vm.startPrank(alice);
        tokenA.approve(address(perp), 10e18);
        vm.expectRevert();
        perp.openPosition(IPerpMarket.OpenOrder(makeAddr("m"), address(tokenA), 10e18, 0, 20e18, 0, 0), 2);
        vm.stopPrank();

        // Unpause -> Stage 3 works again (representative).
        vm.prank(admin);
        aclC.unpauseGlobal();
        tokenA.mint(alice, 10e18);
        vm.startPrank(alice);
        tokenA.approve(address(perp), 10e18);
        bytes32 pid = perp.openPosition(IPerpMarket.OpenOrder(makeAddr("m2"), address(tokenA), 10e18, 0, 20e18, 0, 0), 2);
        vm.stopPrank();
        (,,,,,,, PerpetualContract.Status st) = perp.positions(pid);
        assertEq(uint256(st), uint256(PerpetualContract.Status.Pending), "unpause restores");
    }

    // ---------------- Cross-stage fees ----------------
    function _crossStageFees() internal {
        // Authorize this test as a collector to represent Stage 1 (SWAP) and Stage 3 (PERP) fees.
        vm.startPrank(admin);
        feeC.setAuthorizedCollector(address(this), true);
        feeC.setFeeSchedule(keccak256("SWAP"), 30);
        feeC.setFeeSchedule(keccak256("PERPETUAL"), 50);
        vm.stopPrank();

        MockERC20 feeTok = new MockERC20("Fee", "FEE", 18);
        feeTok.mint(address(this), 600e18);
        feeTok.approve(address(sys.feeCollector()), 600e18);
        sys.feeCollector().collectFee(keccak256("SWAP"), address(feeTok), 100e18); // Stage 1
        sys.feeCollector().collectFee(keccak256("PREDICTION_MARKET"), address(feeTok), 200e18); // Stage 2
        sys.feeCollector().collectFee(keccak256("PERPETUAL"), address(feeTok), 300e18); // Stage 3

        assertEq(sys.feeCollector().accumulatedFees(address(feeTok)), 600e18, "combined fees");

        address r1 = makeAddr("feeR1");
        address r2 = makeAddr("feeR2");
        address[] memory rs = new address[](2);
        uint256[] memory sh = new uint256[](2);
        rs[0] = r1; rs[1] = r2; sh[0] = 6000; sh[1] = 4000;
        vm.prank(admin);
        feeC.distributeFees(address(feeTok), rs, sh);
        assertEq(feeTok.balanceOf(r1), 360e18, "fee split 60%");
        assertEq(feeTok.balanceOf(r2), 240e18, "fee split 40%");
    }
}
