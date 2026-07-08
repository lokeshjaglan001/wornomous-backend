// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {IEntryPoint} from "@account-abstraction/contracts/interfaces/IEntryPoint.sol";

import {FullSystemDeployer} from "../../script/DeployFullSystem.s.sol";
import {AccessControlContract} from "../../src/core/AccessControlContract.sol";
import {MockEntryPoint} from "../mocks/MockEntryPoint.sol";

/// @notice Guards the deploy script's security-critical step: after handoff the deployer contract must
///         hold NO admin authority and the real admin must hold it, with cross-stage wiring intact.
contract DeployFullSystemTest is Test {
    function test_handoffGrantsAdminAndRenouncesDeployer() public {
        FullSystemDeployer d = new FullSystemDeployer();
        address admin = makeAddr("admin");

        d.deployAndHandoff(admin, IEntryPoint(address(new MockEntryPoint())));

        AccessControlContract acl = d.acl();

        // Real admin holds authority.
        assertTrue(acl.hasRole(acl.DEFAULT_ADMIN_ROLE(), admin), "admin lacks DEFAULT_ADMIN");
        assertTrue(acl.hasRole(acl.ADMIN_ROLE(), admin), "admin lacks ADMIN");

        // Deployer kept nothing.
        assertFalse(acl.hasRole(acl.DEFAULT_ADMIN_ROLE(), address(d)), "deployer kept DEFAULT_ADMIN");
        assertFalse(acl.hasRole(acl.ADMIN_ROLE(), address(d)), "deployer kept ADMIN");

        // Cross-stage wiring survived (sample: PM is an executor, options a fee collector).
        assertTrue(acl.hasRole(acl.EXECUTOR_ROLE(), address(d.predictionMarket())), "PM not executor");
        assertTrue(acl.hasRole(acl.AUTOMATION_ROLE(), address(d.liquidationKeeper())), "keeper not automation");

        // Trust-surface: PM holds the NARROW dispute role, never blanket ADMIN (can't reach upgrade/pause).
        assertTrue(acl.hasRole(acl.DISPUTE_ROLE(), address(d.predictionMarket())), "PM not dispute module");
        assertFalse(acl.hasRole(acl.ADMIN_ROLE(), address(d.predictionMarket())), "PM must NOT hold ADMIN");
    }
}
