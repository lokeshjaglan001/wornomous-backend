// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @title IRegistry
/// @notice Adapter-lookup surface consumed by RouterContract and VaultContract.
interface IRegistry {
    function getAdapter(bytes32 protocolId) external view returns (address);
    function isApprovedAdapter(address adapter) external view returns (bool);
}
