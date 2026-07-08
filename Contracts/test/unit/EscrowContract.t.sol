// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {AccessControlContract} from "../../src/core/AccessControlContract.sol";
import {EscrowContract} from "../../src/core/EscrowContract.sol";
import {MockERC20} from "../mocks/MockERC20.sol";

contract EscrowContractTest is Test {
    AccessControlContract acl;
    EscrowContract escrow;
    MockERC20 token;

    address admin = makeAddr("admin");
    address automation = makeAddr("automation");
    address depositor = makeAddr("depositor");
    address recipient = makeAddr("recipient");

    bytes32 constant EID = keccak256("escrow-1");
    uint256 constant AMT = 1_000e18;

    function setUp() public {
        acl = AccessControlContract(
            address(new ERC1967Proxy(address(new AccessControlContract()), abi.encodeCall(AccessControlContract.initialize, (admin))))
        );
        escrow = EscrowContract(
            address(new ERC1967Proxy(address(new EscrowContract()), abi.encodeCall(EscrowContract.initialize, (address(acl)))))
        );
        token = new MockERC20("Tok", "TOK", 18);
        bytes32 autoRole = acl.AUTOMATION_ROLE();
        bytes32 dispRole = acl.DISPUTE_ROLE(); // cache before prank (view call would consume it)
        vm.prank(admin);
        acl.grantRole(autoRole, automation);
        vm.prank(admin);
        acl.grantRole(dispRole, admin); // dispute-module role for extendDispute

        token.mint(depositor, AMT);
        vm.prank(depositor);
        token.approve(address(escrow), AMT);
    }

    function _lock(uint256 timeout) internal {
        vm.prank(depositor);
        escrow.lock(EID, address(token), recipient, AMT, keccak256("cond"), timeout);
    }

    function test_LockThenRelease() public {
        _lock(block.timestamp + 1 days);
        vm.prank(automation);
        escrow.release(EID);
        assertEq(token.balanceOf(recipient), AMT);
        assertEq(uint8(escrow.getEscrowStatus(EID)), 2); // Released
    }

    function test_RefundBeforeTimeoutReverts() public {
        _lock(block.timestamp + 1 days);
        vm.prank(depositor);
        vm.expectRevert();
        escrow.refund(EID);
    }

    function test_RefundAfterTimeoutSucceeds() public {
        uint256 t = block.timestamp + 1 days;
        _lock(t);
        vm.warp(t + 1);
        vm.prank(depositor);
        escrow.refund(EID);
        assertEq(token.balanceOf(depositor), AMT);
    }

    function test_DoubleReleaseReverts() public {
        _lock(block.timestamp + 1 days);
        vm.startPrank(automation);
        escrow.release(EID);
        vm.expectRevert();
        escrow.release(EID);
        vm.stopPrank();
    }

    function test_DoubleRefundReverts() public {
        uint256 t = block.timestamp + 1 days;
        _lock(t);
        vm.warp(t + 1);
        vm.startPrank(depositor);
        escrow.refund(EID);
        vm.expectRevert();
        escrow.refund(EID);
        vm.stopPrank();
    }

    function test_ExtendDisputePushesTimeout() public {
        uint256 t = block.timestamp + 1 days;
        _lock(t);
        uint256 newT = t + 2 days;
        vm.prank(admin);
        escrow.extendDispute(EID, newT);

        // Refund at old timeout now fails.
        vm.warp(t + 1);
        vm.prank(depositor);
        vm.expectRevert();
        escrow.refund(EID);

        // Succeeds after new timeout.
        vm.warp(newT + 1);
        vm.prank(depositor);
        escrow.refund(EID);
        assertEq(token.balanceOf(depositor), AMT);
    }

    function test_ReleaseRequiresAutomationRole() public {
        _lock(block.timestamp + 1 days);
        vm.prank(depositor);
        vm.expectRevert();
        escrow.release(EID);
    }
}
