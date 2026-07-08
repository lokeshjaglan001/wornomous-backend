// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @title IOptimisticOracleV3
/// @notice Minimal surface of UMA's Optimistic Oracle V3 used by UMAOracleProvider. Matches the live
///         OOv3 ABI (assert a claim under a bond + liveness window; settle after the window to read the
///         truth outcome). Full struct getters are intentionally omitted — the provider tracks the
///         liveness window locally to avoid decoding OOv3's nested Assertion struct.
interface IOptimisticOracleV3 {
    function assertTruth(
        bytes calldata claim,
        address asserter,
        address callbackRecipient,
        address escalationManager,
        uint64 liveness,
        IERC20 currency,
        uint256 bond,
        bytes32 identifier,
        bytes32 domainId
    ) external returns (bytes32 assertionId);

    /// @notice Settles the assertion (reverts if the liveness window has not passed or a dispute is
    ///         unresolved) and returns whether it settled as true.
    function settleAndGetAssertionResult(bytes32 assertionId) external returns (bool);

    function getMinimumBond(address currency) external view returns (uint256);

    function defaultIdentifier() external view returns (bytes32);

    function defaultCurrency() external view returns (IERC20);
}
