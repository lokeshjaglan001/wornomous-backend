// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @title SafeExecution
/// @notice Shared safety primitives imported by every fund-moving WORNOMOUS contract.
/// @dev Implemented as a library with `internal` functions only so it is inlined into
///      consumers at compile time — zero extra deployment cost, no external calls.
library SafeExecution {
    // ---------------------------------------------------------------------
    // Custom errors (cheaper than string reverts)
    // ---------------------------------------------------------------------
    error InsufficientBalance(uint256 available, uint256 required);
    error Unauthorized(address caller);
    error DeadlineExceeded(uint256 deadline, uint256 nowTs);
    error SlippageExceeded(uint256 minOut, uint256 actualOut);
    error ZeroAmount();
    error ZeroAddress();

    /// @notice Revert if `block.timestamp` has passed `deadline`.
    function checkDeadline(uint256 deadline) internal view {
        if (block.timestamp > deadline) {
            revert DeadlineExceeded(deadline, block.timestamp);
        }
    }

    /// @notice Revert if `amountOut` is below the caller's declared `minOut`.
    function checkSlippage(uint256 amountOut, uint256 minOut) internal pure {
        if (amountOut < minOut) {
            revert SlippageExceeded(minOut, amountOut);
        }
    }
}
