// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @title EigenLayer minimal interfaces
/// @notice Trimmed surfaces of EigenLayer's StrategyManager + DelegationManager + AllocationManager
///         used by RestakingAdapter. These evolve — confirm the live ABI before mainnet deployment.

interface IStrategyManager {
    function depositIntoStrategy(address strategy, address token, uint256 amount)
        external
        returns (uint256 shares);

    function stakerStrategyShares(address staker, address strategy) external view returns (uint256);
}

struct SignatureWithExpiry {
    bytes signature;
    uint256 expiry;
}

interface IDelegationManager {
    function delegateTo(
        address operator,
        SignatureWithExpiry calldata approverSignatureAndExpiry,
        bytes32 approverSalt
    ) external;

    /// @notice Mandatory unbonding delay (in blocks) enforced by the protocol on withdrawals.
    function minWithdrawalDelayBlocks() external view returns (uint256);

    /// @notice Total shares delegated to `operator` for `strategy` (concentration signal).
    function operatorShares(address operator, address strategy) external view returns (uint256);
}

interface IAllocationManager {
    /// @notice Current max magnitude for `operator` on `strategy`, in WAD (1e18). It starts at WAD and
    ///         is reduced proportionally each time the operator is slashed — a REAL, live slashing
    ///         signal (magnitude < WAD ⇒ has been slashed). Replaces the prior WORNOMOUS-invented count.
    function getMaxMagnitude(address operator, address strategy) external view returns (uint64);
}
