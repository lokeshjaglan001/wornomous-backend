// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {WORNOMOUSStack} from "../util/WORNOMOUSDeployer.sol";
import {AccessControlContract} from "../../src/core/AccessControlContract.sol";
import {PerpetualContract} from "../../src/derivatives/PerpetualContract.sol";
import {OptionsContract} from "../../src/derivatives/OptionsContract.sol";
import {LiquidationKeeperContract} from "../../src/core/LiquidationKeeperContract.sol";
import {RestakingAdapter} from "../../src/adapters/RestakingAdapter.sol";
import {IPerpMarket} from "../../src/interfaces/IPerpMarket.sol";
import {MockPerpVenue, MockPriceFeed, MockEigenLayer} from "../mocks/MockStage3.sol";
import {MockERC20} from "../mocks/MockERC20.sol";

/// @notice Branch-coverage top-ups for Stage 3 core contracts.
contract Stage3ExtrasTest is Test {
    WORNOMOUSStack stack;
    address user = makeAddr("user");
    address market = makeAddr("market");

    function setUp() public {
        stack = new WORNOMOUSStack();
        stack.deployStage1(address(this), 1_000e18, 2);
    }

    function _perp() internal returns (PerpetualContract p, MockPerpVenue v, MockERC20 c) {
        p = PerpetualContract(payable(address(new ERC1967Proxy(address(new PerpetualContract()), abi.encodeCall(PerpetualContract.initialize, (address(stack.acl()), address(stack.registry()), address(stack.feeCollector())))))));
        v = new MockPerpVenue();
        c = new MockERC20("USDC", "USDC", 6);
        stack.registry().registerAdapter(p.PERP_VENUE(), address(v), 1);
    }

    function _order(MockERC20 c, uint256 amt, uint8 dir, uint256 size)
        internal
        view
        returns (IPerpMarket.OpenOrder memory)
    {
        return IPerpMarket.OpenOrder(market, address(c), amt, dir, size, 0, 0);
    }

    function _openExec(PerpetualContract p, MockPerpVenue v, MockERC20 c, uint256 amt)
        internal
        returns (bytes32 pid)
    {
        c.mint(user, amt);
        vm.startPrank(user);
        c.approve(address(p), amt);
        pid = p.openPosition(_order(c, amt, 0, amt * 3), 3);
        vm.stopPrank();
        v.execute(v.lastOrderKey(), 0); // keeper executes -> Open
    }

    function _close(PerpetualContract p, MockERC20 c, bytes32 pid)
        internal
        view
        returns (IPerpMarket.CloseOrder memory)
    {
        (,,,,,, bytes32 pk,) = p.positions(pid);
        return IPerpMarket.CloseOrder(pk, market, address(c), 300e6, 0, 0, 0, address(p));
    }

    // ---------------- Perpetual ----------------
    function test_Perp_SetMaxLeverageAndReverts() public {
        (PerpetualContract p,,) = _perp();
        p.setMaxLeverage(10);
        assertEq(p.maxLeverage(), 10);
        vm.expectRevert();
        p.setMaxLeverage(0);
    }

    function test_Perp_OpenBadInputs() public {
        (PerpetualContract p,, MockERC20 c) = _perp();
        c.mint(user, 100e6);
        vm.startPrank(user);
        c.approve(address(p), 100e6);
        vm.expectRevert();
        p.openPosition(_order(c, 0, 0, 0), 3); // amount 0
        vm.expectRevert();
        p.openPosition(_order(c, 100e6, 2, 300e6), 3); // direction > 1
        vm.stopPrank();
    }

    function test_Perp_CloseNonOwnerReverts() public {
        (PerpetualContract p, MockPerpVenue v, MockERC20 c) = _perp();
        bytes32 pid = _openExec(p, v, c, 100e6);
        IPerpMarket.CloseOrder memory co = _close(p, c, pid);
        vm.prank(makeAddr("other"));
        vm.expectRevert();
        p.closePosition(pid, co);
    }

    function test_Perp_FundingRateAndLiquidatableView() public {
        (PerpetualContract p, MockPerpVenue v, MockERC20 c) = _perp();
        v.setFundingRate(-5);
        assertEq(p.getFundingRate(market), -5);
        bytes32 pid = _openExec(p, v, c, 100e6);
        assertFalse(p.isPositionLiquidatable(pid)); // open, healthy
        assertFalse(p.isPositionLiquidatable(keccak256("nope"))); // not open
    }

    // ---------------- LiquidationKeeper ----------------
    function test_Keeper_NonPerpTypeReverts() public {
        (PerpetualContract p,,) = _perp();
        LiquidationKeeperContract lk = LiquidationKeeperContract(address(new ERC1967Proxy(address(new LiquidationKeeperContract()), abi.encodeCall(LiquidationKeeperContract.initialize, (address(stack.acl()), address(stack.registry()), address(p))))));
        bytes32 LENDING = lk.LENDING();
        vm.expectRevert();
        lk.checkLiquidatable(keccak256("x"), LENDING);
        vm.expectRevert();
        lk.executeLiquidation(keccak256("x"), LENDING);
    }

    function test_Keeper_RewardClampedToBalance() public {
        (PerpetualContract p, MockPerpVenue v, MockERC20 c) = _perp();
        LiquidationKeeperContract lk = LiquidationKeeperContract(address(new ERC1967Proxy(address(new LiquidationKeeperContract()), abi.encodeCall(LiquidationKeeperContract.initialize, (address(stack.acl()), address(stack.registry()), address(p))))));
        stack.acl().grantRole(stack.acl().AUTOMATION_ROLE(), address(lk));
        MockERC20 rwd = new MockERC20("R", "R", 18);
        lk.setKeeperConfig(address(rwd), 1_000e18); // bounty > pool balance
        rwd.mint(address(lk), 10e18); // only 10 in pool

        bytes32 pid = _openExec(p, v, c, 100e6);
        v.setLiquidatable(v.positionKey(address(p), market, address(c), true), true);
        bytes32 PERP = lk.PERP();
        address keeper = makeAddr("k");
        vm.prank(keeper);
        uint256 reward = lk.executeLiquidation(pid, PERP);
        assertEq(reward, 10e18); // clamped to available balance
    }

    // ---------------- Options ----------------
    function test_Options_SetEscrowZeroReverts() public {
        OptionsContract o = OptionsContract(address(new ERC1967Proxy(address(new OptionsContract()), abi.encodeCall(OptionsContract.initialize, (address(stack.acl()), address(stack.registry()), address(stack.feeCollector()), address(stack.settlement()))))));
        vm.expectRevert();
        o.setEscrow(address(0));
    }

    function test_Options_PutAndBadInputs() public {
        MockPriceFeed feed = new MockPriceFeed();
        MockERC20 und = new MockERC20("U", "U", 18);
        OptionsContract o = OptionsContract(address(new ERC1967Proxy(address(new OptionsContract()), abi.encodeCall(OptionsContract.initialize, (address(stack.acl()), address(stack.registry()), address(stack.feeCollector()), address(stack.settlement()))))));
        o.setEscrow(address(stack.escrow()));
        stack.registry().registerAdapter(o.PRICE_FEED(), address(feed), 1);
        stack.acl().grantRole(stack.acl().EXECUTOR_ROLE(), address(o));
        stack.acl().grantRole(stack.acl().AUTOMATION_ROLE(), address(o));

        // bad optionType
        und.mint(user, 100e18);
        vm.startPrank(user);
        und.approve(address(o), 100e18);
        vm.expectRevert();
        o.writeOption(OptionsContract.OptionParams(address(und), 100e18, block.timestamp + 1 days, 2, 100e18));

        // put option, ITM (price < strike)
        bytes32 oid = o.writeOption(OptionsContract.OptionParams(address(und), 100e18, block.timestamp + 1 days, 1, 100e18));
        vm.stopPrank();
        feed.setPrice(address(und), 60e18); // put ITM, intrinsic 40
        vm.prank(user);
        o.exercise(oid);
        assertEq(stack.settlement().getClaimable(user, oid), 40e18);
    }

    function test_Options_ExerciseNonHolderReverts() public {
        MockPriceFeed feed = new MockPriceFeed();
        MockERC20 und = new MockERC20("U", "U", 18);
        OptionsContract o = OptionsContract(address(new ERC1967Proxy(address(new OptionsContract()), abi.encodeCall(OptionsContract.initialize, (address(stack.acl()), address(stack.registry()), address(stack.feeCollector()), address(stack.settlement()))))));
        o.setEscrow(address(stack.escrow()));
        stack.registry().registerAdapter(o.PRICE_FEED(), address(feed), 1);
        und.mint(user, 100e18);
        vm.startPrank(user);
        und.approve(address(o), 100e18);
        bytes32 oid = o.writeOption(OptionsContract.OptionParams(address(und), 100e18, block.timestamp + 1 days, 0, 100e18));
        vm.stopPrank();
        vm.prank(makeAddr("notHolder"));
        vm.expectRevert();
        o.exercise(oid);
    }

    // ---------------- RestakingAdapter ----------------
    function test_Restaking_AdapterViewsAndExecute() public {
        MockEigenLayer eigen = new MockEigenLayer();
        MockERC20 tok = new MockERC20("S", "S", 18);
        address strat = makeAddr("strat");
        RestakingAdapter r = new RestakingAdapter(address(eigen), address(eigen), address(eigen), strat, address(tok), address(stack.acl()));
        address operator = makeAddr("op");
        r.setApprovedOperator(operator, true);

        bytes memory params = abi.encode(operator, uint256(50e18));
        assertEq(r.getQuote(params), 50e18);
        (address target,) = r.buildTx(params);
        assertEq(target, address(eigen));

        // executeAdapter: funds pre-sent to adapter (Router pattern)
        tok.mint(address(r), 50e18);
        uint256 shares = r.executeAdapter(params);
        assertEq(shares, 50e18);
        assertEq(abi.decode(r.getPositions(address(r)), (uint256)), 50e18);

        vm.expectRevert();
        r.unstake(0, 1); // zero amount
    }
}
