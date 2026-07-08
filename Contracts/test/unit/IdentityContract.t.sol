// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {AccessControlContract} from "../../src/core/AccessControlContract.sol";
import {IdentityContract} from "../../src/core/IdentityContract.sol";
import {MockCredentialVerifier} from "../mocks/MockStage3.sol";

contract IdentityContractTest is Test {
    AccessControlContract acl;
    IdentityContract identity;
    MockCredentialVerifier verifier;

    address admin = address(this);
    address user = makeAddr("user");
    address stranger = makeAddr("stranger");
    bytes32 constant KYC = keccak256("KYC");
    bytes32 constant DAO = keccak256("DAO_REP");

    function setUp() public {
        acl = AccessControlContract(
            address(new ERC1967Proxy(address(new AccessControlContract()), abi.encodeCall(AccessControlContract.initialize, (admin))))
        );
        identity = IdentityContract(
            address(new ERC1967Proxy(address(new IdentityContract()), abi.encodeCall(IdentityContract.initialize, (address(acl)))))
        );
        verifier = new MockCredentialVerifier();
        identity.registerVerifier(KYC, address(verifier));
    }

    function test_Attest_OnlyRegisteredVerifier() public {
        vm.prank(stranger);
        vm.expectRevert();
        identity.attestCredential(user, KYC, "");
    }

    function test_Attest_RevertsIfVerifyFalse() public {
        verifier.setResult(false);
        vm.prank(address(verifier));
        vm.expectRevert();
        identity.attestCredential(user, KYC, "");
    }

    function test_AttestThenRevoke() public {
        vm.prank(address(verifier));
        identity.attestCredential(user, KYC, "");
        assertTrue(identity.hasCredential(user, KYC));

        vm.prank(address(verifier));
        identity.revokeCredential(user, KYC);
        assertFalse(identity.hasCredential(user, KYC));
    }

    function test_ReputationFormula() public {
        // 0 credentials -> 0
        assertEq(identity.getReputationScore(user), 0);

        // 1 credential, age 0 -> 100
        vm.prank(address(verifier));
        identity.attestCredential(user, KYC, "");
        assertEq(identity.getReputationScore(user), 100);

        // add second credential type -> 200
        MockCredentialVerifier v2 = new MockCredentialVerifier();
        identity.registerVerifier(DAO, address(v2));
        vm.prank(address(v2));
        identity.attestCredential(user, DAO, "");
        assertEq(identity.getReputationScore(user), 200);

        // age 90 days -> +3 months*10 = 30
        vm.warp(block.timestamp + 90 days);
        assertEq(identity.getReputationScore(user), 200 + 30);

        // revoke one -> 100 + 30
        vm.prank(address(verifier));
        identity.revokeCredential(user, KYC);
        assertEq(identity.getReputationScore(user), 100 + 30);
    }

    function test_AdminCanRevoke() public {
        vm.prank(address(verifier));
        identity.attestCredential(user, KYC, "");
        identity.revokeCredential(user, KYC); // admin (this)
        assertFalse(identity.hasCredential(user, KYC));
    }
}
