// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @notice Downstream target for smart-account tests. `spend(uint256)` matches the session-key
///         amount-extraction convention (first uint256 arg). `boom()` always reverts, to test that
///         `execute` bubbles the original revert reason.
contract MockSpendTarget {
    uint256 public lastSpend;
    address public lastCaller;

    error Boom(string why);

    function spend(uint256 amount) external {
        lastSpend = amount;
        lastCaller = msg.sender;
    }

    /// @notice Struct-wrapped spend: the amount is the 2nd ABI word (index 1), not the 1st. Under the
    ///         old first-word decoder this read `token` (near-zero) and bypassed the cap.
    struct SpendParams {
        address token;
        uint256 amount;
    }

    function spendStruct(SpendParams calldata p) external {
        lastSpend = p.amount;
        lastCaller = msg.sender;
    }

    function boom() external pure {
        revert Boom("kaboom");
    }
}
