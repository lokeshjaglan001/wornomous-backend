// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IPerpMarket, IPerpCallbackReceiver} from "../../src/interfaces/IPerpMarket.sol";
import {IOptionsSettlement} from "../../src/interfaces/IOptionsSettlement.sol";
import {ICredentialVerifier} from "../../src/interfaces/ICredentialVerifier.sol";
import {
    IStrategyManager,
    IDelegationManager,
    IAllocationManager,
    SignatureWithExpiry
} from "../../src/interfaces/IEigenLayer.sol";

/// @notice Async GMX-style perp venue test-double. Orders are enqueued; a test drives the
///         execution/cancellation callbacks into PerpetualContract via `execute`/`cancel`, mirroring a
///         keeper executing in a later block.
contract MockPerpVenue is IPerpMarket {
    using SafeERC20 for IERC20;

    struct Order {
        address perp; // caller (PerpetualContract) to call back
        address collateralToken;
        address market;
        uint8 direction;
        address receiver; // decrease-order collateral receiver
        bool increase;
        bool exists;
    }

    uint256 public nonce;
    bytes32 public lastOrderKey;
    mapping(bytes32 => Order) public orders;
    mapping(bytes32 => bool) public liquidatable;
    int256 public fundingRate;

    function positionKey(address account, address market, address collateralToken, bool isLong)
        external
        pure
        returns (bytes32)
    {
        return keccak256(abi.encode(account, market, collateralToken, isLong));
    }

    function createIncreaseOrder(OpenOrder calldata o) external payable returns (bytes32 key) {
        IERC20(o.collateralToken).safeTransferFrom(msg.sender, address(this), o.collateralAmount);
        key = keccak256(abi.encode("order", ++nonce));
        orders[key] = Order(msg.sender, o.collateralToken, o.market, o.direction, address(0), true, true);
        lastOrderKey = key;
    }

    function createDecreaseOrder(CloseOrder calldata o) external payable returns (bytes32 key) {
        key = keccak256(abi.encode("order", ++nonce));
        orders[key] = Order(msg.sender, o.collateralToken, o.market, 0, o.receiver, false, true);
        lastOrderKey = key;
    }

    function isLiquidatable(bytes32 positionKey_) external view returns (bool) {
        return liquidatable[positionKey_];
    }

    function getFundingRate(address) external view returns (int256) {
        return fundingRate;
    }

    // ---- test drivers (simulate the keeper executing/cancelling) ----

    /// @notice Execute an order. For a decrease, `returnedCollateral` collateral tokens are sent to the
    ///         receiver (the perp) before the callback, as GMX settles collateral on execution.
    function execute(bytes32 key, uint256 returnedCollateral) external {
        Order memory o = orders[key];
        require(o.exists, "no order");
        delete orders[key];
        bytes32 posKey = keccak256(abi.encode(o.perp, o.market, o.collateralToken, o.direction == 0));
        if (!o.increase && returnedCollateral > 0) {
            IERC20(o.collateralToken).safeTransfer(o.receiver, returnedCollateral);
        }
        IPerpCallbackReceiver(o.perp).onOrderExecuted(key, posKey, o.increase, o.increase ? 0 : returnedCollateral);
    }

    function cancel(bytes32 key, uint256 refund) external {
        Order memory o = orders[key];
        require(o.exists, "no order");
        delete orders[key];
        if (refund > 0) IERC20(o.collateralToken).safeTransfer(o.perp, refund);
        IPerpCallbackReceiver(o.perp).onOrderCancelled(key, refund);
    }

    function setLiquidatable(bytes32 positionKey_, bool v) external {
        liquidatable[positionKey_] = v;
    }

    function setFundingRate(int256 r) external {
        fundingRate = r;
    }
}

/// @notice Settable price feed for options ITM checks.
contract MockPriceFeed is IOptionsSettlement {
    mapping(address => uint256) public prices;

    function setPrice(address underlying, uint256 price) external {
        prices[underlying] = price;
    }

    function getPrice(address underlying) external view returns (uint256) {
        return prices[underlying];
    }
}

/// @notice Credential verifier with a settable verify() result.
contract MockCredentialVerifier is ICredentialVerifier {
    bool public result = true;

    function setResult(bool v) external {
        result = v;
    }

    function isCredentialVerifier() external pure returns (bool) {
        return true;
    }

    function verify(address, bytes calldata) external view returns (bool) {
        return result;
    }
}

/// @notice Mock EigenLayer StrategyManager + DelegationManager + AllocationManager with a configurable
///         operator max-magnitude (WAD = never slashed; lower = slashed).
contract MockEigenLayer is IStrategyManager, IDelegationManager, IAllocationManager {
    mapping(address => mapping(address => uint256)) public shares; // staker => strategy => shares
    mapping(address => address) public delegatedTo;
    mapping(address => mapping(address => uint256)) public opShares;
    mapping(address => uint64) private _magnitude; // operator => max magnitude (0 default => set below)
    uint256 public delayBlocks = 50400; // ~7 days at 12s blocks

    function depositIntoStrategy(address strategy, address, uint256 amount) external returns (uint256) {
        shares[msg.sender][strategy] += amount;
        return amount;
    }

    function stakerStrategyShares(address staker, address strategy) external view returns (uint256) {
        return shares[staker][strategy];
    }

    function delegateTo(address operator, SignatureWithExpiry calldata, bytes32) external {
        delegatedTo[msg.sender] = operator;
    }

    function minWithdrawalDelayBlocks() external view returns (uint256) {
        return delayBlocks;
    }

    function operatorShares(address operator, address strategy) external view returns (uint256) {
        return opShares[operator][strategy];
    }

    /// @dev Default (unset) magnitude reads as WAD (never slashed); a test sets a lower value to
    ///      simulate a slashed operator.
    function getMaxMagnitude(address operator, address) external view returns (uint64) {
        uint64 m = _magnitude[operator];
        return m == 0 ? uint64(1e18) : m;
    }

    function setMagnitude(address operator, uint64 m) external {
        _magnitude[operator] = m;
    }

    function setOperatorShares(address operator, address strategy, uint256 s) external {
        opShares[operator][strategy] = s;
    }
}
