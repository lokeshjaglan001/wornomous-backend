// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @title IOracleProvider
/// @notice Common interface every concrete oracle provider (UMA, Chainlink, custom multisig)
///         implements so OracleAdapterContract stays provider-agnostic.
interface IOracleProvider {
    /// @notice Marker used by OracleAdapterContract to validate a provider on registration.
    function isOracleProvider() external pure returns (bool);

    /// @notice Kick off resolution for `marketId`. Provider later calls back into the adapter's
    ///         `receiveResult` once it has a (dispute-cleared) answer.
    function requestResolution(bytes32 marketId, bytes calldata oracleQuery) external;

    /// @notice Whether the provider's dispute window for `marketId` is still open.
    function isDisputeWindowOpen(bytes32 marketId) external view returns (bool);
}
