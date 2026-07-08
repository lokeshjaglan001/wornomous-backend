// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @title IPerpOracleModule
/// @notice Swappable price/liquidation read module for a perp venue adapter. Implemented per-chain
///         against the venue's Reader + a price source (for GMX v2: the GMX Reader + Chainlink feeds,
///         building the GMX `MarketPrices` struct). Kept separate from the adapter because the
///         venue-Reader ABI + price scaling are chain/version specific and fork-validated in isolation,
///         while the adapter's custody logic stays stable.
interface IPerpOracleModule {
    /// @notice Whether the venue position `positionKey` is currently liquidatable, per the venue Reader
    ///         evaluated against live prices.
    function isLiquidatable(bytes32 positionKey) external view returns (bool);

    /// @notice Current funding rate for `market` (venue units).
    function getFundingRate(address market) external view returns (int256);
}
