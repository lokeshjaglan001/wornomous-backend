// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {AccessControlContract} from "../../src/core/AccessControlContract.sol";
import {SafeExecution} from "../../src/libraries/SafeExecution.sol";

contract AccessControlContractTest is Test {
    AccessControlContract acl;
    address admin = makeAddr("admin");
    address agent = makeAddr("agent");
    address stranger = makeAddr("stranger");

    function setUp() public {
        address impl = address(new AccessControlContract());
        acl = AccessControlContract(
            address(new ERC1967Proxy(impl, abi.encodeCall(AccessControlContract.initialize, (admin))))
        );
    }

    function test_AdminRoleAssigned() public view {
        assertTrue(acl.hasRole(acl.ADMIN_ROLE(), admin));
        assertTrue(acl.hasRole(acl.DEFAULT_ADMIN_ROLE(), admin));
    }

    function test_NonAdmin_SetSpendingCap_Reverts() public {
        vm.prank(stranger);
        vm.expectRevert();
        acl.setSpendingCap(agent, 100, 1 days);
    }

    function test_SpendingCap_AccumulatesAndBlocks() public {
        vm.prank(admin);
        acl.setSpendingCap(agent, 100, 1 days);

        assertTrue(acl.checkSpendingCap(agent, 60)); // 60 <= 100
        assertTrue(acl.checkSpendingCap(agent, 40)); // 100 <= 100
        assertFalse(acl.checkSpendingCap(agent, 1)); // 101 > 100 -> blocked, no state change
    }

    function test_SpendingCap_WindowResets() public {
        vm.prank(admin);
        acl.setSpendingCap(agent, 100, 1 days);

        assertTrue(acl.checkSpendingCap(agent, 100));
        assertFalse(acl.checkSpendingCap(agent, 1));

        vm.warp(block.timestamp + 1 days + 1);
        assertTrue(acl.checkSpendingCap(agent, 100)); // window rolled over
    }

    function test_ValidateSessionKey() public {
        (address signer, uint256 pk) = makeAddrAndKey("session");
        bytes32 msgHash = keccak256("hello");
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, msgHash);
        bytes memory sig = abi.encodePacked(r, s, v);

        assertTrue(acl.validateSessionKey(sig, msgHash, signer));
        assertFalse(acl.validateSessionKey(sig, msgHash, stranger));
    }

    function test_Timelock_ProposeThenExecute() public {
        bytes32 actionId = keccak256("action-1");
        vm.prank(admin);
        acl.proposeAdminAction(actionId, "");

        // Too early
        vm.prank(admin);
        vm.expectRevert();
        acl.executeAfterTimelock(actionId);

        vm.warp(block.timestamp + acl.TIMELOCK_DELAY());
        vm.prank(admin);
        acl.executeAfterTimelock(actionId);
        assertTrue(acl.isActionExecuted(actionId));
    }

    function test_PauseUnpause() public {
        assertFalse(acl.paused());
        vm.prank(admin);
        acl.pauseGlobal();
        assertTrue(acl.paused());
        vm.prank(admin);
        acl.unpauseGlobal();
        assertFalse(acl.paused());
    }

    function test_UpgradeBlockedWithoutTimelock() public {
        address newImpl = address(new AccessControlContract());
        vm.prank(admin);
        vm.expectRevert();
        acl.upgradeToAndCall(newImpl, "");
    }

    function testFuzz_SpendingCap_NeverExceedsCapWithinWindow(uint256 cap, uint256[] memory spends) public {
        cap = bound(cap, 1, 1e30);
        vm.prank(admin);
        acl.setSpendingCap(agent, cap, 365 days); // single long window

        uint256 allowed;
        for (uint256 i; i < spends.length && i < 50; ++i) {
            uint256 amt = bound(spends[i], 1, 1e30);
            if (acl.checkSpendingCap(agent, amt)) {
                allowed += amt;
            }
            assertLe(allowed, cap); // cumulative allowed spend never exceeds cap in-window
        }
    }
}
