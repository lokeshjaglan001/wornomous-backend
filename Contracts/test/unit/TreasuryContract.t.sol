// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {AccessControlContract} from "../../src/core/AccessControlContract.sol";
import {TreasuryContract} from "../../src/core/TreasuryContract.sol";
import {MockERC20} from "../mocks/MockERC20.sol";

contract TreasuryContractTest is Test {
    AccessControlContract acl;
    TreasuryContract treasury;
    MockERC20 token;

    address admin = makeAddr("admin");
    address admin2 = makeAddr("admin2");
    address admin3 = makeAddr("admin3");
    address payee = makeAddr("payee");

    uint256 constant THRESHOLD = 1_000e18;
    uint256 constant REQUIRED = 2;

    function setUp() public {
        acl = AccessControlContract(
            address(new ERC1967Proxy(address(new AccessControlContract()), abi.encodeCall(AccessControlContract.initialize, (admin))))
        );
        treasury = TreasuryContract(
            address(new ERC1967Proxy(address(new TreasuryContract()), abi.encodeCall(TreasuryContract.initialize, (address(acl), THRESHOLD, REQUIRED))))
        );
        token = new MockERC20("Tok", "TOK", 18);
        vm.startPrank(admin);
        acl.grantRole(acl.ADMIN_ROLE(), admin2);
        acl.grantRole(acl.ADMIN_ROLE(), admin3);
        vm.stopPrank();

        token.mint(address(this), 10_000e18);
        token.approve(address(treasury), 10_000e18);
        treasury.depositERC20(address(token), 10_000e18);
    }

    function test_BelowThreshold_ExecutesAfterUnlock() public {
        uint256 unlock = block.timestamp + 1 days;
        vm.prank(admin);
        bytes32 id = treasury.scheduleWithdrawal(address(token), payee, 500e18, unlock);

        vm.warp(unlock);
        treasury.executeWithdrawal(id);
        assertEq(token.balanceOf(payee), 500e18);
    }

    function test_AboveThreshold_BlocksUntilConfirmed() public {
        uint256 unlock = block.timestamp + 1 days;
        vm.prank(admin);
        bytes32 id = treasury.scheduleWithdrawal(address(token), payee, 2_000e18, unlock);
        vm.warp(unlock);

        // No confirmations yet -> blocked.
        vm.expectRevert();
        treasury.executeWithdrawal(id);

        vm.prank(admin);
        treasury.confirmWithdrawal(id);
        // Only 1 confirmation, need 2 -> still blocked.
        vm.expectRevert();
        treasury.executeWithdrawal(id);

        vm.prank(admin2);
        treasury.confirmWithdrawal(id);
        treasury.executeWithdrawal(id);
        assertEq(token.balanceOf(payee), 2_000e18);
    }

    function test_SameAdminConfirmTwice_DoesNotDoubleCount() public {
        uint256 unlock = block.timestamp + 1 days;
        vm.prank(admin);
        bytes32 id = treasury.scheduleWithdrawal(address(token), payee, 2_000e18, unlock);

        vm.prank(admin);
        treasury.confirmWithdrawal(id);
        vm.prank(admin);
        vm.expectRevert(); // already confirmed
        treasury.confirmWithdrawal(id);
    }

    function test_CancelledCannotExecute() public {
        uint256 unlock = block.timestamp + 1 days;
        vm.prank(admin);
        bytes32 id = treasury.scheduleWithdrawal(address(token), payee, 500e18, unlock);
        vm.prank(admin);
        treasury.cancelWithdrawal(id);

        vm.warp(unlock);
        vm.expectRevert();
        treasury.executeWithdrawal(id);
    }

    function test_ExecutedCannotReplay() public {
        uint256 unlock = block.timestamp + 1 days;
        vm.prank(admin);
        bytes32 id = treasury.scheduleWithdrawal(address(token), payee, 500e18, unlock);
        vm.warp(unlock);
        treasury.executeWithdrawal(id);
        vm.expectRevert();
        treasury.executeWithdrawal(id);
    }
}
