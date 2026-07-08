// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @notice Stub oracle for Stage 2 prediction-market use. Not exercised by Stage 1 tests; created
///         now so Stage 2 has less setup work.
contract MockOracle {
    mapping(bytes32 => uint256) public prices;
    mapping(bytes32 => bool) public resolved;
    mapping(bytes32 => uint256) public outcomes;

    function setPrice(bytes32 feedId, uint256 price) external {
        prices[feedId] = price;
    }

    function getPrice(bytes32 feedId) external view returns (uint256) {
        return prices[feedId];
    }

    function resolve(bytes32 marketId, uint256 outcome) external {
        resolved[marketId] = true;
        outcomes[marketId] = outcome;
    }

    function getOutcome(bytes32 marketId) external view returns (bool, uint256) {
        return (resolved[marketId], outcomes[marketId]);
    }
}
