// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @title GMX v2 (Synthetics) interfaces
/// @notice Surfaces of GMX v2 used by GMXPerpAdapter: ExchangeRouter (order creation via multicall),
///         the OrderHandler callback (IOrderCallbackReceiver), and Reader (funding). GMX is
///         ASYNCHRONOUS — createOrder enqueues; a keeper executes later and fires the callback.
///
///         The Order.Props and EventUtils.EventLogData struct layouts MUST match GMX's on-chain
///         definitions exactly, or the keeper's callback ABI-decode reverts. They are replicated from
///         GMX v2 public source; VALIDATE against the live contracts (env-gated fork test) before
///         mainnet — GMX periodically revises these.

enum OrderType {
    MarketSwap,
    LimitSwap,
    MarketIncrease,
    LimitIncrease,
    MarketDecrease,
    LimitDecrease,
    StopLossDecrease,
    Liquidation
}

enum DecreasePositionSwapType {
    NoSwap,
    SwapPnlTokenToCollateralToken,
    SwapCollateralTokenToPnlToken
}

// ----- createOrder params -----

struct CreateOrderParamsAddresses {
    address receiver;
    address cancellationReceiver;
    address callbackContract;
    address uiFeeReceiver;
    address market;
    address initialCollateralToken;
    address[] swapPath;
}

struct CreateOrderParamsNumbers {
    uint256 sizeDeltaUsd;
    uint256 initialCollateralDeltaAmount;
    uint256 triggerPrice;
    uint256 acceptablePrice;
    uint256 executionFee;
    uint256 callbackGasLimit;
    uint256 minOutputAmount;
    uint256 validFromTime;
}

struct CreateOrderParams {
    CreateOrderParamsAddresses addresses;
    CreateOrderParamsNumbers numbers;
    OrderType orderType;
    DecreasePositionSwapType decreasePositionSwapType;
    bool isLong;
    bool shouldUnwrapNativeToken;
    bool autoCancel;
    bytes32 referralCode;
}

interface IGMXExchangeRouter {
    function sendWnt(address receiver, uint256 amount) external payable;
    function sendTokens(address token, address receiver, uint256 amount) external payable;
    function createOrder(CreateOrderParams calldata params) external payable returns (bytes32 key);
    function multicall(bytes[] calldata data) external payable returns (bytes[] memory results);
    /// @notice The Router that pulls approved tokens on sendTokens; adapter approves this.
    function router() external view returns (address);
}

// ----- Order.Props (callback payload) -----

struct OrderAddresses {
    address account;
    address receiver;
    address cancellationReceiver;
    address callbackContract;
    address uiFeeReceiver;
    address market;
    address initialCollateralToken;
    address[] swapPath;
}

struct OrderNumbers {
    OrderType orderType;
    DecreasePositionSwapType decreasePositionSwapType;
    uint256 sizeDeltaUsd;
    uint256 initialCollateralDeltaAmount;
    uint256 triggerPrice;
    uint256 acceptablePrice;
    uint256 executionFee;
    uint256 callbackGasLimit;
    uint256 minOutputAmount;
    uint256 updatedAtTime;
    uint256 validFromTime;
}

struct OrderFlags {
    bool isLong;
    bool shouldUnwrapNativeToken;
    bool isFrozen;
    bool autoCancel;
}

struct OrderProps {
    OrderAddresses addresses;
    OrderNumbers numbers;
    OrderFlags flags;
}

// ----- EventUtils.EventLogData (callback payload) -----

struct AddressKeyValue {
    string key;
    address value;
}

struct AddressArrayKeyValue {
    string key;
    address[] value;
}

struct AddressItems {
    AddressKeyValue[] items;
    AddressArrayKeyValue[] arrayItems;
}

struct UintKeyValue {
    string key;
    uint256 value;
}

struct UintArrayKeyValue {
    string key;
    uint256[] value;
}

struct UintItems {
    UintKeyValue[] items;
    UintArrayKeyValue[] arrayItems;
}

struct IntKeyValue {
    string key;
    int256 value;
}

struct IntArrayKeyValue {
    string key;
    int256[] value;
}

struct IntItems {
    IntKeyValue[] items;
    IntArrayKeyValue[] arrayItems;
}

struct BoolKeyValue {
    string key;
    bool value;
}

struct BoolArrayKeyValue {
    string key;
    bool[] value;
}

struct BoolItems {
    BoolKeyValue[] items;
    BoolArrayKeyValue[] arrayItems;
}

struct Bytes32KeyValue {
    string key;
    bytes32 value;
}

struct Bytes32ArrayKeyValue {
    string key;
    bytes32[] value;
}

struct Bytes32Items {
    Bytes32KeyValue[] items;
    Bytes32ArrayKeyValue[] arrayItems;
}

struct BytesKeyValue {
    string key;
    bytes value;
}

struct BytesArrayKeyValue {
    string key;
    bytes[] value;
}

struct BytesItems {
    BytesKeyValue[] items;
    BytesArrayKeyValue[] arrayItems;
}

struct StringKeyValue {
    string key;
    string value;
}

struct StringArrayKeyValue {
    string key;
    string[] value;
}

struct StringItems {
    StringKeyValue[] items;
    StringArrayKeyValue[] arrayItems;
}

struct EventLogData {
    AddressItems addressItems;
    UintItems uintItems;
    IntItems intItems;
    BoolItems boolItems;
    Bytes32Items bytes32Items;
    BytesItems bytesItems;
    StringItems stringItems;
}

/// @notice Implemented by GMXPerpAdapter; called by the GMX OrderHandler after keeper execution.
interface IOrderCallbackReceiver {
    function afterOrderExecution(bytes32 key, OrderProps calldata order, EventLogData calldata eventData) external;
    function afterOrderCancellation(bytes32 key, OrderProps calldata order, EventLogData calldata eventData)
        external;
}
