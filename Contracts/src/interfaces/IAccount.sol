// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @title IWORNOMOUSAccount
/// @notice WORNOMOUS-specific smart-account surface layered on top of ERC-4337's `BaseAccount`
///         (session keys + selector allowlists + spending-cap enforcement via AccessControlContract).
///         The ERC-4337 `validateUserOp` itself comes from account-abstraction's `IAccount`.
interface IWORNOMOUSAccount {
    function owner() external view returns (address);

    function registerSessionKey(
        address sessionKey,
        uint256 validUntil,
        bytes4[] calldata allowedSelectors,
        uint256[] calldata spendWords
    ) external;

    function revokeSessionKey(address sessionKey) external;

    function isSessionKeyAllowed(address sessionKey, bytes4 selector) external view returns (bool);

    function execute(address target, uint256 value, bytes calldata data) external;
}
