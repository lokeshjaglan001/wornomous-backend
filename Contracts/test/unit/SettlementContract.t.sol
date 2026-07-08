// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {AccessControlContract} from "../../src/core/AccessControlContract.sol";
import {SettlementContract} from "../../src/core/SettlementContract.sol";
import {MockERC20} from "../mocks/MockERC20.sol";
import {MockMaliciousToken} from "../mocks/MockMaliciousToken.sol";

contract SettlementContractTest is Test {
    AccessControlContract acl;
    SettlementContract settlement;
    MockERC20 token;

    address admin = makeAddr("admin");
    address executor = makeAddr("executor");
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");

    bytes32 constant ID = keccak256("payout-1");

    function setUp() public {
        acl = AccessControlContract(
            address(new ERC1967Proxy(address(new AccessControlContract()), abi.encodeCall(AccessControlContract.initialize, (admin))))
        );
        settlement = SettlementContract(
            address(new ERC1967Proxy(address(new SettlementContract()), abi.encodeCall(SettlementContract.initialize, (address(acl)))))
        );
        token = new MockERC20("Tok", "TOK", 18);
        bytes32 execRole = acl.EXECUTOR_ROLE();
        vm.prank(admin);
        acl.grantRole(execRole, executor);
    }

    function _distribute() internal {
        address[] memory users = new address[](2);
        uint256[] memory amounts = new uint256[](2);
        users[0] = alice;
        users[1] = bob;
        amounts[0] = 100e18;
        amounts[1] = 50e18;
        token.mint(address(settlement), 150e18);
        vm.prank(executor);
        settlement.distribute(ID, address(token), users, amounts);
    }

    function test_DistributeCreditsBalances() public {
        _distribute();
        assertEq(settlement.getClaimable(alice, ID), 100e18);
        assertEq(settlement.getClaimable(bob, ID), 50e18);
    }

    function test_ClaimTransfersAndZeroes() public {
        _distribute();
        vm.prank(alice);
        uint256 amt = settlement.claim(ID);
        assertEq(amt, 100e18);
        assertEq(token.balanceOf(alice), 100e18);
        assertEq(settlement.getClaimable(alice, ID), 0);
    }

    function test_DoubleClaimReverts() public {
        _distribute();
        vm.startPrank(alice);
        settlement.claim(ID);
        vm.expectRevert();
        settlement.claim(ID);
        vm.stopPrank();
    }

    function test_ReentrancyBlocked() public {
        MockMaliciousToken evil = new MockMaliciousToken();
        address[] memory users = new address[](1);
        uint256[] memory amounts = new uint256[](1);
        users[0] = alice;
        amounts[0] = 100e18;
        evil.mint(address(settlement), 100e18);
        vm.prank(executor);
        settlement.distribute(ID, address(evil), users, amounts);

        // Arm reentry: on transfer out of settlement, re-enter claim.
        evil.setAttack(address(settlement), ID);

        vm.prank(alice);
        settlement.claim(ID);

        // Reentrant claim was blocked; alice received exactly one payout.
        assertEq(evil.balanceOf(alice), 100e18);
        assertTrue(evil.reentryReverted());
        assertEq(settlement.getClaimable(alice, ID), 0);
    }
}
