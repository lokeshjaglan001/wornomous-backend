// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @title IPricingModule
/// @notice Pluggable market-making model for PredictionMarketContract. LMSR now; AMM / hybrid /
///         order-book can be added later as new modules without changing the market contract.
interface IPricingModule {
    function getPrice(bytes32 marketId, uint8 outcome, uint256[] calldata quantities, uint256 liquidityParam)
        external
        pure
        returns (uint256);

    function getCostOfTrade(
        bytes32 marketId,
        uint256[] calldata quantitiesBefore,
        uint256[] calldata quantitiesAfter,
        uint256 liquidityParam
    ) external pure returns (int256);

    /// @notice Absolute cost C(q) of a quantity vector. Used to seed a market's solvency funding.
    function getCost(bytes32 marketId, uint256[] calldata quantities, uint256 liquidityParam)
        external
        pure
        returns (uint256);

    /// @notice Marker for a lightweight interface check by PredictionMarketContract.
    function isPricingModule() external pure returns (bool);
}
