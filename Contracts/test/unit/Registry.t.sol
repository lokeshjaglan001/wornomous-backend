// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {AccessControlContract} from "../../src/core/AccessControlContract.sol";
import {Registry} from "../../src/core/Registry.sol";

contract RegistryTest is Test {
    AccessControlContract acl;
    Registry registry;
    address admin = makeAddr("admin");
    address stranger = makeAddr("stranger");
    address adapterA = makeAddr("adapterA");
    address adapterB = makeAddr("adapterB");

    bytes32 constant PID_A = keccak256("UNISWAP");
    bytes32 constant PID_B = keccak256("AAVE");

    function setUp() public {
        acl = AccessControlContract(
            address(new ERC1967Proxy(address(new AccessControlContract()), abi.encodeCall(AccessControlContract.initialize, (admin))))
        );
        registry = Registry(
            address(new ERC1967Proxy(address(new Registry()), abi.encodeCall(Registry.initialize, (address(acl)))))
        );
    }

    function test_Unauthorized_CannotRegister() public {
        vm.prank(stranger);
        vm.expectRevert();
        registry.registerAdapter(PID_A, adapterA, 1);
    }

    function test_RegisterThenGet() public {
        vm.prank(admin);
        registry.registerAdapter(PID_A, adapterA, 1);
        assertEq(registry.getAdapter(PID_A), adapterA);
        assertTrue(registry.isApprovedAdapter(adapterA));
    }

    function test_DeprecateThenGetReverts() public {
        vm.startPrank(admin);
        registry.registerAdapter(PID_A, adapterA, 1);
        registry.deprecateAdapter(PID_A);
        vm.stopPrank();

        vm.expectRevert();
        registry.getAdapter(PID_A);
        assertFalse(registry.isApprovedAdapter(adapterA));
    }

    function test_ListActiveExcludesDeprecated() public {
        vm.startPrank(admin);
        registry.registerAdapter(PID_A, adapterA, 1);
        registry.registerAdapter(PID_B, adapterB, 1);
        registry.deprecateAdapter(PID_A);
        vm.stopPrank();

        bytes32[] memory active = registry.listActiveAdapters();
        assertEq(active.length, 1);
        assertEq(active[0], PID_B);
    }

    function test_ZeroAddressReverts() public {
        vm.prank(admin);
        vm.expectRevert();
        registry.registerAdapter(PID_A, address(0), 1);
    }
}
