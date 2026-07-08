// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {UUPSUpgradeable} from "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {IAccessControlContract} from "../interfaces/IAccessControlContract.sol";
import {SafeExecution} from "../libraries/SafeExecution.sol";

/// @title WORNOMOUSBase
/// @notice Shared base for every non-AccessControl upgradeable Stage 1 contract. Wires the
///         central AccessControlContract for role checks + global pause, and gates UUPS
///         upgrades behind that contract's timelock.
abstract contract WORNOMOUSBase is Initializable, UUPSUpgradeable {
    IAccessControlContract public accessControl;

    error GloballyPaused();

    // solhint-disable-next-line func-name-mixedcase
    function __WORNOMOUSBase_init(address accessControl_) internal onlyInitializing {
        if (accessControl_ == address(0)) revert SafeExecution.ZeroAddress();
        __UUPSUpgradeable_init();
        accessControl = IAccessControlContract(accessControl_);
    }

    /// @notice Require `msg.sender` to hold `role` in the central AccessControlContract.
    modifier onlyACRole(bytes32 role) {
        if (!accessControl.hasRole(role, msg.sender)) {
            revert SafeExecution.Unauthorized(msg.sender);
        }
        _;
    }

    /// @notice Revert if the global pause switch is active.
    modifier whenNotPausedGlobal() {
        if (accessControl.paused()) revert GloballyPaused();
        _;
    }

    /// @dev Upgrade requires ADMIN_ROLE AND a completed timelock cycle for (this, newImpl).
    function _authorizeUpgrade(address newImplementation) internal view override {
        if (!accessControl.hasRole(accessControl.ADMIN_ROLE(), msg.sender)) {
            revert SafeExecution.Unauthorized(msg.sender);
        }
        bytes32 actionId = keccak256(abi.encode("UPGRADE", address(this), newImplementation));
        if (!accessControl.isActionExecuted(actionId)) {
            revert SafeExecution.Unauthorized(msg.sender);
        }
    }

    uint256[49] private __gap;
}
