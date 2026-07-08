// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {IEntryPoint} from "@account-abstraction/contracts/interfaces/IEntryPoint.sol";
import {AccessControlContract} from "../../src/core/AccessControlContract.sol";
import {WalletFactory} from "../../src/wallet/WalletFactory.sol";
import {MockEntryPoint} from "../mocks/MockEntryPoint.sol";

contract WalletFactoryTest is Test {
    AccessControlContract acl;
    WalletFactory factory;
    address admin = makeAddr("admin");
    address owner = makeAddr("owner");

    function setUp() public {
        acl = AccessControlContract(
            address(new ERC1967Proxy(address(new AccessControlContract()), abi.encodeCall(AccessControlContract.initialize, (admin))))
        );
        factory = new WalletFactory(IEntryPoint(address(new MockEntryPoint())), address(acl));
    }

    function test_CreateMatchesGetAddress() public {
        bytes32 salt = keccak256("s1");
        address predicted = factory.getAddress(owner, salt);
        address created = factory.createAccount(owner, salt);
        assertEq(created, predicted);
        assertGt(created.code.length, 0);
    }

    function test_CreateIdempotent() public {
        bytes32 salt = keccak256("s2");
        address a1 = factory.createAccount(owner, salt);
        address a2 = factory.createAccount(owner, salt); // no revert, same address
        assertEq(a1, a2);
    }
}
