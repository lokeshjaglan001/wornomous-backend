// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {ReentrancyGuardUpgradeable} from
    "@openzeppelin/contracts-upgradeable/utils/ReentrancyGuardUpgradeable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {WORNOMOUSBase} from "../core/WORNOMOUSBase.sol";
import {IRegistry} from "../interfaces/IRegistry.sol";
import {IOptionsSettlement} from "../interfaces/IOptionsSettlement.sol";
import {SafeExecution} from "../libraries/SafeExecution.sol";

interface IEscrowLike {
    function lock(bytes32 escrowId, address token, address recipient, uint256 amount, bytes32 unlockCondition, uint256 timeoutTimestamp) external;
    function release(bytes32 escrowId) external;
    function refund(bytes32 escrowId) external;
}

interface ISettlementLike {
    function distribute(bytes32 id, address token, address[] calldata users, uint256[] calldata amounts) external;
}

/// @title OptionsContract
/// @notice Native minimal covered-options implementation (call/put), collateralised in the
///         underlying. Custody REUSES Stage 1's `EscrowContract`; payout REUSES Stage 1's
///         pull-payment `SettlementContract` — no second custody or payout path is built. Chosen
///         native (vs wrapping Lyra/Premia) because the mechanics are simple, fully collateralised,
///         and avoid an external-venue dependency for a first options primitive; a richer AMM-priced
///         options venue wrap is a future stage.
contract OptionsContract is Initializable, WORNOMOUSBase, ReentrancyGuardUpgradeable {
    using SafeERC20 for IERC20;

    bytes32 public constant PRICE_FEED = keccak256("PRICE_FEED");

    enum Status { None, Written, Exercised, Expired }

    struct OptionInfo {
        address writer;
        address holder;
        address underlying; // also the collateral token (covered option)
        uint256 strike;
        uint256 expiry;
        uint8 optionType; // 0 = call, 1 = put
        uint256 collateral;
        Status status;
    }

    IRegistry public registry;
    address public feeCollector;
    IEscrowLike public escrow;
    ISettlementLike public settlement;

    mapping(bytes32 => OptionInfo) public options;
    uint256 private _nonce;

    struct OptionParams {
        address underlying;
        uint256 strike;
        uint256 expiry;
        uint8 optionType;
        uint256 collateralAmount;
    }

    event OptionWritten(bytes32 indexed optionId, address indexed writer, address underlying, uint256 strike, uint256 expiry, uint8 optionType);
    event OptionExercised(bytes32 indexed optionId, address indexed holder, uint256 payout);
    event OptionExpired(bytes32 indexed optionId);

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    function initialize(address accessControl_, address registry_, address feeCollector_, address settlement_)
        external
        initializer
    {
        __WORNOMOUSBase_init(accessControl_);
        __ReentrancyGuard_init();
        if (registry_ == address(0) || feeCollector_ == address(0) || settlement_ == address(0)) {
            revert SafeExecution.ZeroAddress();
        }
        registry = IRegistry(registry_);
        feeCollector = feeCollector_;
        settlement = ISettlementLike(settlement_);
    }

    /// @notice Wire the escrow used for collateral custody. ADMIN only.
    function setEscrow(address escrow_) external onlyACRole(accessControl.ADMIN_ROLE()) {
        if (escrow_ == address(0)) revert SafeExecution.ZeroAddress();
        escrow = IEscrowLike(escrow_);
    }

    function writeOption(OptionParams calldata params)
        external
        nonReentrant
        whenNotPausedGlobal
        returns (bytes32 optionId)
    {
        if (params.expiry <= block.timestamp) revert SafeExecution.DeadlineExceeded(params.expiry, block.timestamp);
        if (params.collateralAmount == 0) revert SafeExecution.ZeroAmount();
        if (params.optionType > 1) revert SafeExecution.ZeroAmount();

        optionId = keccak256(abi.encode(msg.sender, params.underlying, params.strike, params.expiry, ++_nonce));
        options[optionId] = OptionInfo({
            writer: msg.sender,
            holder: msg.sender, // writer holds initially; secondary transfer is a future enhancement
            underlying: params.underlying,
            strike: params.strike,
            expiry: params.expiry,
            optionType: params.optionType,
            collateral: params.collateralAmount,
            status: Status.Written
        });

        // Pull collateral, lock it in Stage 1's escrow (recipient = this contract on release).
        IERC20(params.underlying).safeTransferFrom(msg.sender, address(this), params.collateralAmount);
        IERC20(params.underlying).forceApprove(address(escrow), params.collateralAmount);
        escrow.lock(optionId, params.underlying, address(this), params.collateralAmount, keccak256("OPTION"), params.expiry);

        emit OptionWritten(optionId, msg.sender, params.underlying, params.strike, params.expiry, params.optionType);
    }

    function exercise(bytes32 optionId) external nonReentrant whenNotPausedGlobal {
        OptionInfo storage o = options[optionId];
        if (o.status != Status.Written) revert SafeExecution.Unauthorized(msg.sender);
        if (msg.sender != o.holder) revert SafeExecution.Unauthorized(msg.sender);
        if (block.timestamp > o.expiry) revert SafeExecution.DeadlineExceeded(o.expiry, block.timestamp);

        // Price and strike are BOTH 18-decimal fixed point (the IOptionsSettlement contract); their
        // difference is an 18-decimal intrinsic value per unit.
        uint256 price = IOptionsSettlement(registry.getAdapter(PRICE_FEED)).getPrice(o.underlying);
        uint256 intrinsic18 = _intrinsic(o.optionType, price, o.strike);
        if (intrinsic18 == 0) revert SafeExecution.SlippageExceeded(1, 0); // out-of-the-money

        // Collateral is denominated in the underlying token's own decimals; the 18-decimal intrinsic
        // must be rescaled to those decimals before it can be compared/capped against collateral.
        // ponytail: assumes underlying exposes ERC20 `decimals()`; standard for every real settlement token.
        uint256 intrinsic = _scaleTo(intrinsic18, IERC20Metadata(o.underlying).decimals());

        // Payout can never exceed the locked collateral (critical financial-safety bound).
        uint256 payout = intrinsic > o.collateral ? o.collateral : intrinsic;
        o.status = Status.Exercised; // effect before interactions

        // Pull collateral out of escrow (this contract is the recipient), then settle.
        escrow.release(optionId);

        // Holder is paid via Stage 1 pull-payment settlement.
        address[] memory users = new address[](1);
        uint256[] memory amounts = new uint256[](1);
        users[0] = o.holder;
        amounts[0] = payout;
        IERC20(o.underlying).safeTransfer(address(settlement), payout);
        settlement.distribute(optionId, o.underlying, users, amounts);

        // Any collateral above the payout returns to the writer.
        uint256 leftover = o.collateral - payout;
        if (leftover > 0) {
            IERC20(o.underlying).safeTransfer(o.writer, leftover);
        }
        emit OptionExercised(optionId, o.holder, payout);
    }

    /// @notice After expiry with no exercise, return the writer's collateral via escrow refund.
    function expire(bytes32 optionId) external nonReentrant {
        OptionInfo storage o = options[optionId];
        if (o.status != Status.Written) revert SafeExecution.Unauthorized(msg.sender);
        if (block.timestamp <= o.expiry) revert SafeExecution.DeadlineExceeded(o.expiry, block.timestamp);
        o.status = Status.Expired; // effect before interaction

        escrow.refund(optionId); // escrow returns collateral to depositor (this contract)
        IERC20(o.underlying).safeTransfer(o.writer, o.collateral);
        emit OptionExpired(optionId);
    }

    function _intrinsic(uint8 optionType, uint256 price, uint256 strike) private pure returns (uint256) {
        if (optionType == 0) {
            return price > strike ? price - strike : 0; // call
        }
        return strike > price ? strike - price : 0; // put
    }

    /// @dev Rescale an 18-decimal value to a token with `dec` decimals.
    function _scaleTo(uint256 amount18, uint8 dec) private pure returns (uint256) {
        if (dec < 18) return amount18 / (10 ** (18 - dec));
        if (dec > 18) return amount18 * (10 ** (dec - 18));
        return amount18;
    }

    function getOption(bytes32 optionId) external view returns (OptionInfo memory) {
        return options[optionId];
    }

    uint256[44] private __gap;
}
