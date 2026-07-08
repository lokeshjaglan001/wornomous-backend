// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @title IOptionsSettlement
/// @notice Price-feed surface OptionsContract resolves (via Registry) to determine in-the-money
///         status and intrinsic value at exercise time. A concrete feed wraps Chainlink or a
///         WORNOMOUS-attested source; the adapter is provider-agnostic.
interface IOptionsSettlement {
    /// @notice Current price of `underlying`, 18-decimal fixed point.
    function getPrice(address underlying) external view returns (uint256);
}
