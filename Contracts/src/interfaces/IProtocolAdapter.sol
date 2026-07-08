// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @title IProtocolAdapter
/// @notice Shared interface every WORNOMOUS protocol adapter must implement so the
///         RouterContract / VaultContract can treat all protocols uniformly.
interface IProtocolAdapter {
    /// @notice Off-chain-friendly view quote for a given encoded params blob.
    function getQuote(bytes calldata params) external view returns (uint256 estimatedOut);

    /// @notice Return the target contract + calldata a caller would use to execute directly.
    function buildTx(bytes calldata params) external view returns (address target, bytes memory callData);

    /// @notice Execute the wrapped protocol action; returns realised output amount.
    function executeAdapter(bytes calldata params) external returns (uint256 amountOut);

    /// @notice Encoded position data for `user` (shape is adapter-specific).
    function getPositions(address user) external view returns (bytes memory);

    /// @notice Coarse risk score for the wrapped protocol (0 = safest).
    function getRiskScore() external view returns (uint256);
}
