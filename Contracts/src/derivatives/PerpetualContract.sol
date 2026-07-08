// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {ReentrancyGuardUpgradeable} from
    "@openzeppelin/contracts-upgradeable/utils/ReentrancyGuardUpgradeable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {WORNOMOUSBase} from "../core/WORNOMOUSBase.sol";
import {IRegistry} from "../interfaces/IRegistry.sol";
import {IPerpMarket, IPerpCallbackReceiver} from "../interfaces/IPerpMarket.sol";
import {SafeExecution} from "../libraries/SafeExecution.sol";

interface IFeeCollectorLike {
    function getFeeSchedule(bytes32 moduleId) external view returns (uint256);
    function collectFee(bytes32 sourceModule, address token, uint256 amount) external;
}

/// @title PerpetualContract
/// @notice THIN, guarded wrapper/router to an existing audited ASYNC perpetual venue (GMX v2),
///         resolved via Registry. WORNOMOUS does NOT implement a custom funding/liquidation engine.
///         Because the venue executes orders asynchronously (keeper submits collateral + ETH exec fee
///         now, settles in a later block), positions move through a state machine:
///
///           Pending  --onOrderExecuted(increase)-->  Open
///           Pending  --onOrderCancelled----------->  Cancelled (collateral refunded)
///           Open     --closePosition/liquidate----->  PendingClose
///           PendingClose --onOrderExecuted(decrease)--> Closed (collateral fee-skimmed, rest to owner)
///           PendingClose --onOrderCancelled--------->  Open (re-openable)
///
///         Settlement callbacks are trusted ONLY from the registered venue. Liquidation is re-verified
///         on the venue before an order is ever forwarded.
contract PerpetualContract is Initializable, WORNOMOUSBase, ReentrancyGuardUpgradeable, IPerpCallbackReceiver {
    using SafeERC20 for IERC20;

    bytes32 public constant PERP_VENUE = keccak256("PERP_VENUE");
    bytes32 public constant FEE_MODULE = keccak256("PERPETUAL");
    uint256 private constant BPS_DENOM = 10_000;

    enum Status { None, Pending, Open, PendingClose, Closed, Cancelled }

    struct PositionInfo {
        address owner;
        address market;
        address collateralToken;
        uint8 direction; // 0 = long, 1 = short
        uint256 collateralAmount;
        uint256 sizeDeltaUsd;
        bytes32 venuePositionKey; // set once the increase executes
        Status status;
    }

    IRegistry public registry;
    address public feeCollector;
    uint256 public maxLeverage;
    uint256 private _nonce;
    /// @dev ETH execution fee the contract forwards for keeper-triggered liquidation orders (funded by
    ///      admin via plain ETH transfer; the keeper carries no venue params).
    uint256 public liquidationExecFee;

    mapping(bytes32 => PositionInfo) public positions; // positionId => info
    mapping(bytes32 => bytes32) public orderToPosition; // venue orderKey => positionId

    event PositionRequested(bytes32 indexed positionId, address indexed owner, bytes32 orderKey);
    event PositionOpened(bytes32 indexed positionId, bytes32 venuePositionKey);
    event PositionCancelled(bytes32 indexed positionId, uint256 refunded);
    event PositionCloseRequested(bytes32 indexed positionId, bytes32 orderKey);
    event PositionClosed(bytes32 indexed positionId, uint256 returned, uint256 fee);
    event PositionCloseReverted(bytes32 indexed positionId);
    event PositionLiquidated(bytes32 indexed positionId, address indexed liquidator, bytes32 orderKey);
    event MaxLeverageSet(uint256 maxLeverage);

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    function initialize(address accessControl_, address registry_, address feeCollector_) external initializer {
        __WORNOMOUSBase_init(accessControl_);
        __ReentrancyGuard_init();
        if (registry_ == address(0) || feeCollector_ == address(0)) revert SafeExecution.ZeroAddress();
        registry = IRegistry(registry_);
        feeCollector = feeCollector_;
        maxLeverage = 5; // conservative start; raise only after real production data justifies it
    }

    /// @dev The venue may refund unused ETH execution fee.
    receive() external payable {}

    function setMaxLeverage(uint256 lev) external onlyACRole(accessControl.ADMIN_ROLE()) {
        if (lev == 0) revert SafeExecution.ZeroAmount();
        maxLeverage = lev;
        emit MaxLeverageSet(lev);
    }

    /// @notice Set the ETH execution fee forwarded for keeper liquidation orders. ADMIN only.
    function setLiquidationExecFee(uint256 fee) external onlyACRole(accessControl.ADMIN_ROLE()) {
        liquidationExecFee = fee;
    }

    function _venue() private view returns (IPerpMarket) {
        return IPerpMarket(registry.getAdapter(PERP_VENUE));
    }

    modifier onlyVenue() {
        if (msg.sender != registry.getAdapter(PERP_VENUE)) revert SafeExecution.Unauthorized(msg.sender);
        _;
    }

    // ------------------------------------------------------------------ Open
    /// @notice Enqueue an open order on the venue. Pulls `order.collateralAmount` of the collateral
    ///         token from the caller and forwards it + the ETH execution fee (msg.value) to the venue.
    ///         The position is Pending until the venue's execution callback fires.
    /// @param leverage Declared leverage, capped by `maxLeverage` as a WORNOMOUS guardrail; the venue
    ///        enforces the true max-leverage bound at execution.
    function openPosition(IPerpMarket.OpenOrder calldata order, uint256 leverage)
        external
        payable
        nonReentrant
        whenNotPausedGlobal
        returns (bytes32 positionId)
    {
        if (leverage == 0 || leverage > maxLeverage) revert SafeExecution.SlippageExceeded(maxLeverage, leverage);
        if (order.collateralAmount == 0) revert SafeExecution.ZeroAmount();
        if (order.direction > 1) revert SafeExecution.ZeroAmount();
        if (order.executionFee != msg.value) revert SafeExecution.SlippageExceeded(order.executionFee, msg.value);
        if (order.collateralToken == address(0) || order.market == address(0)) revert SafeExecution.ZeroAddress();

        // Pull collateral from the user, let the venue pull it from us at order creation.
        IERC20(order.collateralToken).safeTransferFrom(msg.sender, address(this), order.collateralAmount);
        IERC20(order.collateralToken).forceApprove(address(_venue()), order.collateralAmount);

        bytes32 orderKey = _venue().createIncreaseOrder{value: msg.value}(order);

        positionId = keccak256(abi.encode(msg.sender, order.market, block.timestamp, ++_nonce));
        positions[positionId] = PositionInfo({
            owner: msg.sender,
            market: order.market,
            collateralToken: order.collateralToken,
            direction: order.direction,
            collateralAmount: order.collateralAmount,
            sizeDeltaUsd: order.sizeDeltaUsd,
            venuePositionKey: bytes32(0),
            status: Status.Pending
        });
        orderToPosition[orderKey] = positionId;
        emit PositionRequested(positionId, msg.sender, orderKey);
    }

    // ------------------------------------------------------------------ Close
    /// @notice Enqueue a close order for an Open position. Only the owner. Realised collateral is
    ///         returned to THIS contract on execution, then fee-skimmed and forwarded to the owner.
    function closePosition(bytes32 positionId, IPerpMarket.CloseOrder calldata order)
        external
        payable
        nonReentrant
        whenNotPausedGlobal
    {
        PositionInfo storage p = positions[positionId];
        if (p.status != Status.Open) revert SafeExecution.Unauthorized(msg.sender);
        if (p.owner != msg.sender) revert SafeExecution.Unauthorized(msg.sender);
        bytes32 orderKey = _submitClose(positionId, p, order);
        emit PositionCloseRequested(positionId, orderKey);
    }

    /// @notice Liquidate a position. AUTOMATION_ROLE only (keeper). Re-verifies on the venue first, then
    ///         builds a full-close decrease order from stored position data, funded by `liquidationExecFee`
    ///         held by this contract — so the keeper carries no venue params.
    function liquidate(bytes32 positionId)
        external
        nonReentrant
        onlyACRole(accessControl.AUTOMATION_ROLE())
    {
        PositionInfo storage p = positions[positionId];
        if (p.status != Status.Open) revert SafeExecution.Unauthorized(msg.sender);
        if (!_venue().isLiquidatable(p.venuePositionKey)) revert SafeExecution.Unauthorized(msg.sender);

        IPerpMarket.CloseOrder memory order = IPerpMarket.CloseOrder({
            positionKey: p.venuePositionKey,
            market: p.market,
            collateralToken: p.collateralToken,
            sizeDeltaUsd: p.sizeDeltaUsd, // full close
            collateralDeltaUsd: 0,
            acceptablePrice: 0, // market execution
            executionFee: liquidationExecFee,
            receiver: address(this)
        });
        p.status = Status.PendingClose;
        // ETH recipient is the ADMIN-configured venue (registry.getAdapter(PERP_VENUE)), never a
        // user-supplied address — not an arbitrary send despite slither's heuristic.
        // slither-disable-next-line arbitrary-send-eth
        bytes32 orderKey = _venue().createDecreaseOrder{value: liquidationExecFee}(order);
        orderToPosition[orderKey] = positionId;
        emit PositionLiquidated(positionId, msg.sender, orderKey);
    }

    /// @dev Shared close/liquidate submission: validate exec fee, mark PendingClose, enqueue the
    ///      decrease order with this contract as the collateral receiver.
    function _submitClose(bytes32 positionId, PositionInfo storage p, IPerpMarket.CloseOrder calldata order)
        private
        returns (bytes32 orderKey)
    {
        if (order.executionFee != msg.value) revert SafeExecution.SlippageExceeded(order.executionFee, msg.value);
        if (order.receiver != address(this)) revert SafeExecution.Unauthorized(order.receiver);
        if (order.positionKey != p.venuePositionKey) revert SafeExecution.Unauthorized(msg.sender);
        p.status = Status.PendingClose;
        orderKey = _venue().createDecreaseOrder{value: msg.value}(order);
        orderToPosition[orderKey] = positionId;
    }

    // ------------------------------------------------------------------ Venue callbacks
    /// @inheritdoc IPerpCallbackReceiver
    function onOrderExecuted(bytes32 orderKey, bytes32 positionKey_, bool increase, uint256 returnedCollateral)
        external
        nonReentrant
        onlyVenue
    {
        bytes32 positionId = orderToPosition[orderKey];
        if (positionId == bytes32(0)) revert SafeExecution.Unauthorized(msg.sender);
        delete orderToPosition[orderKey];
        PositionInfo storage p = positions[positionId];

        if (increase) {
            if (p.status != Status.Pending) revert SafeExecution.Unauthorized(msg.sender);
            p.venuePositionKey = positionKey_;
            p.status = Status.Open;
            emit PositionOpened(positionId, positionKey_);
        } else {
            if (p.status != Status.PendingClose) revert SafeExecution.Unauthorized(msg.sender);
            p.status = Status.Closed;
            _settle(positionId, p, returnedCollateral);
        }
    }

    /// @inheritdoc IPerpCallbackReceiver
    function onOrderCancelled(bytes32 orderKey, uint256 refundedCollateral) external nonReentrant onlyVenue {
        bytes32 positionId = orderToPosition[orderKey];
        if (positionId == bytes32(0)) revert SafeExecution.Unauthorized(msg.sender);
        delete orderToPosition[orderKey];
        PositionInfo storage p = positions[positionId];

        if (p.status == Status.Pending) {
            // Open failed: refund collateral to the owner.
            p.status = Status.Cancelled;
            if (refundedCollateral > 0) {
                IERC20(p.collateralToken).safeTransfer(p.owner, refundedCollateral);
            }
            emit PositionCancelled(positionId, refundedCollateral);
        } else if (p.status == Status.PendingClose) {
            // Close failed: position stays open; forward any returned collateral to the owner.
            p.status = Status.Open;
            if (refundedCollateral > 0) {
                IERC20(p.collateralToken).safeTransfer(p.owner, refundedCollateral);
            }
            emit PositionCloseReverted(positionId);
        } else {
            revert SafeExecution.Unauthorized(msg.sender);
        }
    }

    /// @dev Fee-skim `returnedCollateral` (already transferred to this contract by the venue) and
    ///      forward the remainder to the position owner.
    function _settle(bytes32 positionId, PositionInfo storage p, uint256 returnedCollateral) private {
        uint256 fee;
        if (returnedCollateral > 0) {
            uint256 feeBps = IFeeCollectorLike(feeCollector).getFeeSchedule(FEE_MODULE);
            fee = (returnedCollateral * feeBps) / BPS_DENOM;
            if (fee > 0) {
                IERC20(p.collateralToken).forceApprove(feeCollector, fee);
                IFeeCollectorLike(feeCollector).collectFee(FEE_MODULE, p.collateralToken, fee);
            }
            IERC20(p.collateralToken).safeTransfer(p.owner, returnedCollateral - fee);
        }
        emit PositionClosed(positionId, returnedCollateral, fee);
    }

    // ------------------------------------------------------------------ Views
    function isPositionLiquidatable(bytes32 positionId) external view returns (bool) {
        PositionInfo storage p = positions[positionId];
        if (p.status != Status.Open) return false;
        return _venue().isLiquidatable(p.venuePositionKey);
    }

    function getFundingRate(address market) external view returns (int256) {
        return _venue().getFundingRate(market);
    }

    uint256[42] private __gap;
}
