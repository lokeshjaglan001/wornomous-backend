// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @title IPerpMarket (async)
/// @notice Async perpetual-venue surface PerpetualContract wraps, modelled on GMX v2: orders are
///         ENQUEUED (collateral + an ETH execution fee are sent up front) and executed by a keeper in a
///         later block, which then settles collateral/PnL and fires a callback. Synchronous return
///         values are only the venue's order key — never the realised position/collateral, which arrive
///         via IPerpCallbackReceiver. WORNOMOUS never trusts a keeper's liquidation claim: it re-checks
///         `isLiquidatable` on the venue before forwarding a liquidation order.
interface IPerpMarket {
    struct OpenOrder {
        address market; // venue market (e.g. GMX GM market token)
        address collateralToken; // token the caller funds + is repaid in
        uint256 collateralAmount; // pulled from the caller (PerpetualContract) before the call
        uint8 direction; // 0 = long, 1 = short
        uint256 sizeDeltaUsd; // position size in USD (venue units)
        uint256 acceptablePrice; // slippage bound for execution
        uint256 executionFee; // ETH forwarded to the venue keeper (== msg.value)
    }

    struct CloseOrder {
        bytes32 positionKey; // venue position identifier from the executed increase
        address market;
        address collateralToken;
        uint256 sizeDeltaUsd; // amount of size to close (full close = whole size)
        uint256 collateralDeltaUsd; // collateral to withdraw
        uint256 acceptablePrice;
        uint256 executionFee;
        address receiver; // where realised collateral is returned (PerpetualContract)
    }

    /// @notice Enqueue an increase (open) order. Collateral is pulled from msg.sender beforehand; the
    ///         ETH execution fee is sent as msg.value. Returns the venue order key.
    function createIncreaseOrder(OpenOrder calldata order) external payable returns (bytes32 orderKey);

    /// @notice Enqueue a decrease (close/liquidate) order. Returns the venue order key.
    function createDecreaseOrder(CloseOrder calldata order) external payable returns (bytes32 orderKey);

    /// @notice Deterministic venue position key for an executed increase.
    function positionKey(address account, address market, address collateralToken, bool isLong)
        external
        pure
        returns (bytes32);

    function isLiquidatable(bytes32 positionKey_) external view returns (bool);

    function getFundingRate(address market) external view returns (int256);
}

/// @title IPerpCallbackReceiver
/// @notice PerpetualContract implements this so the venue can settle an order asynchronously after the
///         keeper executes it. Only the registered venue may call these.
interface IPerpCallbackReceiver {
    /// @param orderKey venue order key returned at submission
    /// @param positionKey_ venue position key (for increases; identifies the resulting position)
    /// @param increase true for an executed increase (open), false for a decrease (close/liquidate)
    /// @param returnedCollateral collateral (in the position's collateral token) the venue transferred
    ///        back to PerpetualContract for a decrease; 0 for an increase
    function onOrderExecuted(bytes32 orderKey, bytes32 positionKey_, bool increase, uint256 returnedCollateral)
        external;

    /// @param orderKey venue order key that was cancelled/failed
    /// @param refundedCollateral collateral the venue returned to PerpetualContract to refund the user
    function onOrderCancelled(bytes32 orderKey, uint256 refundedCollateral) external;
}
