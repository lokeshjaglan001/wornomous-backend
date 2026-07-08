// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {WORNOMOUSStack} from "../util/WORNOMOUSDeployer.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {PerpetualContract} from "../../src/derivatives/PerpetualContract.sol";
import {IPerpMarket} from "../../src/interfaces/IPerpMarket.sol";
import {MockPerpVenue} from "../mocks/MockStage3.sol";
import {MockERC20} from "../mocks/MockERC20.sol";

contract PerpetualContractTest is Test {
    WORNOMOUSStack stack;
    PerpetualContract perp;
    MockPerpVenue venue;
    MockERC20 collateral;

    address user = makeAddr("user");
    address keeper = makeAddr("keeper");
    address market = makeAddr("market");

    function setUp() public {
        stack = new WORNOMOUSStack();
        stack.deployStage1(address(this), 1_000e18, 2); // this = admin
        perp = PerpetualContract(
            payable(address(new ERC1967Proxy(address(new PerpetualContract()), abi.encodeCall(PerpetualContract.initialize, (address(stack.acl()), address(stack.registry()), address(stack.feeCollector()))))))
        );
        venue = new MockPerpVenue();
        collateral = new MockERC20("USDC", "USDC", 6);
        stack.registry().registerAdapter(perp.PERP_VENUE(), address(venue), 1);
        stack.acl().grantRole(stack.acl().AUTOMATION_ROLE(), keeper);
    }

    function _openOrder(uint256 collat) internal view returns (IPerpMarket.OpenOrder memory) {
        return IPerpMarket.OpenOrder({
            market: market,
            collateralToken: address(collateral),
            collateralAmount: collat,
            direction: 0,
            sizeDeltaUsd: collat * 3,
            acceptablePrice: 0,
            executionFee: 0
        });
    }

    function _open(uint256 collat) internal returns (bytes32 pid, bytes32 orderKey) {
        collateral.mint(user, collat);
        vm.startPrank(user);
        collateral.approve(address(perp), collat);
        pid = perp.openPosition(_openOrder(collat), 3);
        vm.stopPrank();
        orderKey = venue.lastOrderKey();
    }

    function _status(bytes32 pid) internal view returns (PerpetualContract.Status s) {
        (,,,,,,, s) = perp.positions(pid);
    }

    function _posKey(bytes32 pid) internal view returns (bytes32 k) {
        (,,,,,, k,) = perp.positions(pid);
    }

    function _closeOrder(bytes32 pid) internal view returns (IPerpMarket.CloseOrder memory) {
        return IPerpMarket.CloseOrder({
            positionKey: _posKey(pid),
            market: market,
            collateralToken: address(collateral),
            sizeDeltaUsd: 300e6,
            collateralDeltaUsd: 0,
            acceptablePrice: 0,
            executionFee: 0,
            receiver: address(perp)
        });
    }

    function test_Open_IsPending() public {
        (bytes32 pid,) = _open(100e6);
        assertEq(uint256(_status(pid)), uint256(PerpetualContract.Status.Pending));
        assertEq(collateral.balanceOf(address(venue)), 100e6); // venue holds collateral
    }

    function test_Open_Execute_BecomesOpen() public {
        (bytes32 pid, bytes32 orderKey) = _open(100e6);
        venue.execute(orderKey, 0);
        assertEq(uint256(_status(pid)), uint256(PerpetualContract.Status.Open));
        assertTrue(_posKey(pid) != bytes32(0));
    }

    function test_Open_Cancel_RefundsOwner() public {
        (bytes32 pid, bytes32 orderKey) = _open(100e6);
        venue.cancel(orderKey, 100e6);
        assertEq(uint256(_status(pid)), uint256(PerpetualContract.Status.Cancelled));
        assertEq(collateral.balanceOf(user), 100e6); // fully refunded
    }

    function test_Open_RevertsExcessLeverage() public {
        collateral.mint(user, 100e6);
        vm.startPrank(user);
        collateral.approve(address(perp), 100e6);
        vm.expectRevert();
        perp.openPosition(_openOrder(100e6), 10); // > maxLeverage 5
        vm.stopPrank();
    }

    function test_Close_Execute_SkimsFeeAndPaysOwner() public {
        (bytes32 pid, bytes32 orderKey) = _open(100e6);
        venue.execute(orderKey, 0); // -> Open

        stack.feeCollector().setFeeSchedule(perp.FEE_MODULE(), 100); // 1%
        stack.feeCollector().setAuthorizedCollector(address(perp), true);

        IPerpMarket.CloseOrder memory co = _closeOrder(pid); // build before prank (positions() eats it)
        vm.prank(user);
        perp.closePosition(pid, co);
        assertEq(uint256(_status(pid)), uint256(PerpetualContract.Status.PendingClose));

        venue.execute(venue.lastOrderKey(), 100e6); // venue returns 100 collateral
        assertEq(uint256(_status(pid)), uint256(PerpetualContract.Status.Closed));
        assertEq(collateral.balanceOf(address(stack.feeCollector())), 1e6); // 1%
        assertEq(collateral.balanceOf(user), 99e6); // remainder
    }

    function test_Close_Cancel_RevertsToOpen() public {
        (bytes32 pid, bytes32 orderKey) = _open(100e6);
        venue.execute(orderKey, 0);
        IPerpMarket.CloseOrder memory co = _closeOrder(pid);
        vm.prank(user);
        perp.closePosition(pid, co);
        venue.cancel(venue.lastOrderKey(), 0);
        assertEq(uint256(_status(pid)), uint256(PerpetualContract.Status.Open));
    }

    function test_Close_OnlyOwner() public {
        (bytes32 pid, bytes32 orderKey) = _open(100e6);
        venue.execute(orderKey, 0);
        IPerpMarket.CloseOrder memory co = _closeOrder(pid);
        vm.prank(keeper);
        vm.expectRevert();
        perp.closePosition(pid, co);
    }

    function test_Liquidate_Flow() public {
        (bytes32 pid, bytes32 orderKey) = _open(100e6);
        venue.execute(orderKey, 0);
        venue.setLiquidatable(venue.positionKey(address(perp), market, address(collateral), true), true);

        vm.prank(keeper);
        perp.liquidate(pid);
        assertEq(uint256(_status(pid)), uint256(PerpetualContract.Status.PendingClose));

        venue.execute(venue.lastOrderKey(), 0);
        assertEq(uint256(_status(pid)), uint256(PerpetualContract.Status.Closed));
    }

    function test_Liquidate_RevertsIfHealthy() public {
        (bytes32 pid, bytes32 orderKey) = _open(100e6);
        venue.execute(orderKey, 0);
        vm.prank(keeper);
        vm.expectRevert(); // not liquidatable
        perp.liquidate(pid);
    }

    function test_Liquidate_OnlyAutomation() public {
        (bytes32 pid, bytes32 orderKey) = _open(100e6);
        venue.execute(orderKey, 0);
        vm.prank(user);
        vm.expectRevert();
        perp.liquidate(pid);
    }

    function test_Callback_OnlyVenue() public {
        (bytes32 pid, bytes32 orderKey) = _open(100e6);
        vm.expectRevert();
        perp.onOrderExecuted(orderKey, bytes32("x"), true, 0); // not the venue
    }
}
