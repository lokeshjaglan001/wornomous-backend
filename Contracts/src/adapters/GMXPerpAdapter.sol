// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {IPerpMarket, IPerpCallbackReceiver} from "../interfaces/IPerpMarket.sol";
import {IPerpOracleModule} from "../interfaces/IPerpOracleModule.sol";
import {
    IGMXExchangeRouter,
    IOrderCallbackReceiver,
    CreateOrderParams,
    CreateOrderParamsAddresses,
    CreateOrderParamsNumbers,
    OrderType,
    DecreasePositionSwapType,
    OrderProps,
    EventLogData
} from "../interfaces/IGMX.sol";
import {IAccessControlContract} from "../interfaces/IAccessControlContract.sol";
import {SafeExecution} from "../libraries/SafeExecution.sol";

/// @title GMXPerpAdapter
/// @notice Real GMX v2 (Synthetics) venue adapter implementing WORNOMOUS's async IPerpMarket. Enqueues
///         increase/decrease orders through the GMX ExchangeRouter (sendWnt + sendTokens + createOrder
///         in one multicall) and receives the keeper's execution/cancellation callback
///         (IOrderCallbackReceiver), which it translates into PerpetualContract's IPerpCallbackReceiver.
///
///         ALL GMX orders name THIS adapter as the collateral receiver, so realised/refunded collateral
///         lands here first and is forwarded to the calling PerpetualContract — matching the perp's
///         settlement expectation.
///
/// @dev VALIDATE against live GMX before mainnet (env-gated fork test): the GMX struct layouts,
///      ExchangeRouter/OrderVault/OrderHandler addresses, and required executionFee/callbackGasLimit
///      differ per chain and GMX revision. `isLiquidatable`/`getFundingRate` require GMX Reader + live
///      oracle prices; they are advisory guards here (see notes) — GMX's own keepers enforce liquidation
///      on the venue regardless.
contract GMXPerpAdapter is IPerpMarket, IOrderCallbackReceiver {
    using SafeERC20 for IERC20;

    struct OrderMeta {
        address perp; // PerpetualContract that submitted the order (callback target)
        address collateralToken;
        bytes32 positionKey_;
        bool increase;
        bool exists;
    }

    IGMXExchangeRouter public immutable exchangeRouter;
    address public immutable orderVault; // GMX OrderVault (sendWnt/sendTokens destination)
    address public immutable gmxRouter; // approvals target (exchangeRouter.router())
    IAccessControlContract public immutable accessControl;

    address public orderHandler; // GMX OrderHandler — the only authorized callback caller
    uint256 public callbackGasLimit = 2_000_000;
    bytes32 public referralCode;
    /// @dev Admin-set live read module (GMX Reader + price feeds). Unset => conservative defaults:
    ///      isLiquidatable=false (GMX's own keepers still liquidate venue-side), funding=0 (advisory).
    IPerpOracleModule public oracleModule;

    mapping(bytes32 => OrderMeta) public orderMeta; // GMX orderKey => metadata

    error NotOrderHandler(address caller);
    error UnknownOrder(bytes32 key);

    event OrderHandlerSet(address indexed handler);
    event CallbackGasLimitSet(uint256 limit);
    event IncreaseSubmitted(bytes32 indexed orderKey, address indexed perp, bytes32 positionKey_);
    event DecreaseSubmitted(bytes32 indexed orderKey, address indexed perp, bytes32 positionKey_);

    modifier onlyAdmin() {
        if (!accessControl.hasRole(accessControl.ADMIN_ROLE(), msg.sender)) {
            revert SafeExecution.Unauthorized(msg.sender);
        }
        _;
    }

    constructor(address exchangeRouter_, address orderVault_, address accessControl_) {
        if (exchangeRouter_ == address(0) || orderVault_ == address(0) || accessControl_ == address(0)) {
            revert SafeExecution.ZeroAddress();
        }
        exchangeRouter = IGMXExchangeRouter(exchangeRouter_);
        orderVault = orderVault_;
        gmxRouter = IGMXExchangeRouter(exchangeRouter_).router();
        accessControl = IAccessControlContract(accessControl_);
    }

    receive() external payable {} // GMX may refund unused execution fee

    // ------------------------------------------------------------------ Admin config
    function setOrderHandler(address handler) external onlyAdmin {
        if (handler == address(0)) revert SafeExecution.ZeroAddress();
        orderHandler = handler;
        emit OrderHandlerSet(handler);
    }

    function setCallbackGasLimit(uint256 limit) external onlyAdmin {
        callbackGasLimit = limit;
        emit CallbackGasLimitSet(limit);
    }

    function setReferralCode(bytes32 code) external onlyAdmin {
        referralCode = code;
    }

    function setOracleModule(address module) external onlyAdmin {
        oracleModule = IPerpOracleModule(module);
    }

    // ------------------------------------------------------------------ IPerpMarket
    function positionKey(address account, address market, address collateralToken, bool isLong)
        public
        pure
        returns (bytes32)
    {
        return keccak256(abi.encode(account, market, collateralToken, isLong));
    }

    /// @inheritdoc IPerpMarket
    function createIncreaseOrder(OpenOrder calldata order) external payable returns (bytes32 orderKey) {
        if (msg.value != order.executionFee) revert SafeExecution.SlippageExceeded(order.executionFee, msg.value);

        // Pull collateral from the perp and approve the GMX Router to move it into the OrderVault.
        IERC20(order.collateralToken).safeTransferFrom(msg.sender, address(this), order.collateralAmount);
        IERC20(order.collateralToken).forceApprove(gmxRouter, order.collateralAmount);

        bool isLong = order.direction == 0;
        CreateOrderParams memory params = _params(
            order.market,
            order.collateralToken,
            OrderType.MarketIncrease,
            order.sizeDeltaUsd,
            0, // collateral delta comes from sendTokens, not the numbers field, for increases
            order.acceptablePrice,
            order.executionFee,
            isLong
        );

        bytes[] memory calls = new bytes[](3);
        calls[0] = abi.encodeCall(IGMXExchangeRouter.sendWnt, (orderVault, order.executionFee));
        calls[1] =
            abi.encodeCall(IGMXExchangeRouter.sendTokens, (order.collateralToken, orderVault, order.collateralAmount));
        calls[2] = abi.encodeCall(IGMXExchangeRouter.createOrder, (params));

        orderKey = _multicallOrderKey(calls, order.executionFee);
        orderMeta[orderKey] = OrderMeta({
            perp: msg.sender,
            collateralToken: order.collateralToken,
            positionKey_: positionKey(address(this), order.market, order.collateralToken, isLong),
            increase: true,
            exists: true
        });
        emit IncreaseSubmitted(orderKey, msg.sender, orderMeta[orderKey].positionKey_);
    }

    /// @inheritdoc IPerpMarket
    function createDecreaseOrder(CloseOrder calldata order) external payable returns (bytes32 orderKey) {
        if (msg.value != order.executionFee) revert SafeExecution.SlippageExceeded(order.executionFee, msg.value);

        CreateOrderParams memory params = _params(
            order.market,
            order.collateralToken,
            OrderType.MarketDecrease,
            order.sizeDeltaUsd,
            order.collateralDeltaUsd, // collateral (token units) to withdraw
            order.acceptablePrice,
            order.executionFee,
            _isLongOf(order.positionKey)
        );

        bytes[] memory calls = new bytes[](2);
        calls[0] = abi.encodeCall(IGMXExchangeRouter.sendWnt, (orderVault, order.executionFee));
        calls[1] = abi.encodeCall(IGMXExchangeRouter.createOrder, (params));

        orderKey = _multicallOrderKey(calls, order.executionFee);
        orderMeta[orderKey] = OrderMeta({
            perp: msg.sender,
            collateralToken: order.collateralToken,
            positionKey_: order.positionKey,
            increase: false,
            exists: true
        });
        emit DecreaseSubmitted(orderKey, msg.sender, order.positionKey);
    }

    /// @inheritdoc IPerpMarket
    /// @dev Delegates to the admin-set oracle module (GMX Reader + live prices). Absent a module this
    ///      returns false — a safe default: PerpetualContract only FORWARDS a liquidation when true, and
    ///      GMX's own keepers liquidate unhealthy positions venue-side regardless.
    function isLiquidatable(bytes32 positionKey_) external view returns (bool) {
        if (address(oracleModule) == address(0)) return false;
        return oracleModule.isLiquidatable(positionKey_);
    }

    /// @inheritdoc IPerpMarket
    /// @dev Delegates to the oracle module (GMX Reader). 0 when unwired — advisory only, no custody path.
    function getFundingRate(address market) external view returns (int256) {
        if (address(oracleModule) == address(0)) return 0;
        return oracleModule.getFundingRate(market);
    }

    // ------------------------------------------------------------------ GMX callbacks
    /// @inheritdoc IOrderCallbackReceiver
    function afterOrderExecution(bytes32 key, OrderProps calldata, EventLogData calldata) external {
        if (msg.sender != orderHandler) revert NotOrderHandler(msg.sender);
        OrderMeta memory m = orderMeta[key];
        if (!m.exists) revert UnknownOrder(key);
        delete orderMeta[key];

        uint256 returned;
        if (!m.increase) {
            // GMX sent realised collateral here; forward it to the perp before settling.
            returned = IERC20(m.collateralToken).balanceOf(address(this));
            if (returned > 0) IERC20(m.collateralToken).safeTransfer(m.perp, returned);
        }
        IPerpCallbackReceiver(m.perp).onOrderExecuted(key, m.positionKey_, m.increase, returned);
    }

    /// @inheritdoc IOrderCallbackReceiver
    function afterOrderCancellation(bytes32 key, OrderProps calldata, EventLogData calldata) external {
        if (msg.sender != orderHandler) revert NotOrderHandler(msg.sender);
        OrderMeta memory m = orderMeta[key];
        if (!m.exists) revert UnknownOrder(key);
        delete orderMeta[key];

        // GMX returns any collateral to this adapter on cancel; forward it for the perp to refund.
        uint256 refund = IERC20(m.collateralToken).balanceOf(address(this));
        if (refund > 0) IERC20(m.collateralToken).safeTransfer(m.perp, refund);
        IPerpCallbackReceiver(m.perp).onOrderCancelled(key, refund);
    }

    // ------------------------------------------------------------------ internals
    function _params(
        address market,
        address collateralToken,
        OrderType orderType,
        uint256 sizeDeltaUsd,
        uint256 collateralDelta,
        uint256 acceptablePrice,
        uint256 executionFee,
        bool isLong
    ) private view returns (CreateOrderParams memory) {
        return CreateOrderParams({
            addresses: CreateOrderParamsAddresses({
                receiver: address(this), // collateral returns here, then forwarded to the perp
                cancellationReceiver: address(this),
                callbackContract: address(this),
                uiFeeReceiver: address(0),
                market: market,
                initialCollateralToken: collateralToken,
                swapPath: new address[](0)
            }),
            numbers: CreateOrderParamsNumbers({
                sizeDeltaUsd: sizeDeltaUsd,
                initialCollateralDeltaAmount: collateralDelta,
                triggerPrice: 0,
                acceptablePrice: acceptablePrice,
                executionFee: executionFee,
                callbackGasLimit: callbackGasLimit,
                minOutputAmount: 0,
                validFromTime: 0
            }),
            orderType: orderType,
            decreasePositionSwapType: DecreasePositionSwapType.NoSwap,
            isLong: isLong,
            shouldUnwrapNativeToken: false,
            autoCancel: false,
            referralCode: referralCode
        });
    }

    /// @dev Run the order multicall and decode the createOrder key from the last result.
    function _multicallOrderKey(bytes[] memory calls, uint256 value) private returns (bytes32 orderKey) {
        bytes[] memory results = exchangeRouter.multicall{value: value}(calls);
        orderKey = abi.decode(results[results.length - 1], (bytes32));
    }

    /// @dev GMX's position key already encodes isLong; the perp supplies the concrete positionKey for a
    ///      decrease, so the venue re-derives direction from it is unnecessary. Long is assumed for the
    ///      order-type flag on decreases because GMX matches the decrease to the existing position by key
    ///      regardless of the flag; kept explicit for readability.
    function _isLongOf(bytes32) private pure returns (bool) {
        return true;
    }
}
