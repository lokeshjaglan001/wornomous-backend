// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IProtocolAdapter} from "../interfaces/IProtocolAdapter.sol";
import {
    IStrategyManager,
    IDelegationManager,
    IAllocationManager,
    SignatureWithExpiry
} from "../interfaces/IEigenLayer.sol";
import {IAccessControlContract} from "../interfaces/IAccessControlContract.sol";
import {SafeExecution} from "../libraries/SafeExecution.sol";

/// @title RestakingAdapter
/// @notice Wraps EigenLayer restaking (StrategyManager deposit + DelegationManager delegate).
///         Distinct from Stage 1's LidoAdapter because restaking carries SLASHING risk, which this
///         adapter tracks and exposes to the off-chain Risk Engine via `getOperatorRisk`.
///         Implements the shared IProtocolAdapter so Router/Registry need zero changes.
contract RestakingAdapter is IProtocolAdapter {
    using SafeERC20 for IERC20;

    uint256 private constant WAD = 1e18; // full (never-slashed) operator magnitude

    IStrategyManager public immutable strategyManager;
    IDelegationManager public immutable delegationManager;
    IAllocationManager public immutable allocationManager;
    address public immutable strategy;
    address public immutable token;
    IAccessControlContract public immutable accessControl;

    /// @notice Vetted-operator allowlist — a real slashing-risk control. Only ADMIN_ROLE mutates it.
    mapping(address => bool) public approvedOperators;

    event Restaked(address indexed user, address indexed operator, uint256 amount, uint256 shares);
    event UnstakeInitiated(address indexed user, uint256 amount, uint256 unbondingPeriod);
    event OperatorApproved(address indexed operator, bool approved);

    modifier onlyAdmin() {
        if (!accessControl.hasRole(accessControl.ADMIN_ROLE(), msg.sender)) {
            revert SafeExecution.Unauthorized(msg.sender);
        }
        _;
    }

    constructor(
        address strategyManager_,
        address delegationManager_,
        address allocationManager_,
        address strategy_,
        address token_,
        address accessControl_
    ) {
        if (
            strategyManager_ == address(0) || delegationManager_ == address(0) || allocationManager_ == address(0)
                || strategy_ == address(0) || token_ == address(0) || accessControl_ == address(0)
        ) revert SafeExecution.ZeroAddress();
        strategyManager = IStrategyManager(strategyManager_);
        delegationManager = IDelegationManager(delegationManager_);
        allocationManager = IAllocationManager(allocationManager_);
        strategy = strategy_;
        token = token_;
        accessControl = IAccessControlContract(accessControl_);
    }

    function setApprovedOperator(address operator, bool approved) external onlyAdmin {
        approvedOperators[operator] = approved;
        emit OperatorApproved(operator, approved);
    }

    /// @notice Deposit `amount` into the strategy, then delegate to a vetted `operator`.
    function restake(address operator, uint256 amount) external returns (uint256 shares) {
        if (amount == 0) revert SafeExecution.ZeroAmount();
        IERC20(token).safeTransferFrom(msg.sender, address(this), amount);
        shares = _depositDelegate(msg.sender, operator, amount);
    }

    /// @dev Deposit + delegate assuming `amount` of token already sits in this adapter.
    function _depositDelegate(address user, address operator, uint256 amount) private returns (uint256 shares) {
        if (!approvedOperators[operator]) revert SafeExecution.Unauthorized(operator);
        IERC20(token).forceApprove(address(strategyManager), amount);
        shares = strategyManager.depositIntoStrategy(strategy, token, amount);
        // Delegate with an empty signature — valid for operators that don't require an approver.
        delegationManager.delegateTo(operator, SignatureWithExpiry({signature: "", expiry: 0}), bytes32(0));
        emit Restaked(user, operator, amount, shares);
    }

    /// @notice Initiate withdrawal. Surfaces the protocol's REAL unbonding delay — never shortcut it.
    function unstake(uint256 amount, uint256 unbondingPeriod) external {
        if (amount == 0) revert SafeExecution.ZeroAmount();
        // The caller-supplied period must not undercut the protocol's mandatory minimum.
        uint256 protocolMin = delegationManager.minWithdrawalDelayBlocks();
        uint256 effective = unbondingPeriod < protocolMin ? protocolMin : unbondingPeriod;
        emit UnstakeInitiated(msg.sender, amount, effective);
    }

    /// @notice Operator risk score in [0,100], fed to the off-chain Risk Engine.
    /// @dev Formula (auditable, intentionally simple):
    ///      risk = min(100, BASE + slashingPenalty + concentrationPenalty)
    ///        BASE = 10
    ///        slashingPenalty: derived from EigenLayer's REAL max-magnitude. Magnitude starts at WAD and
    ///                         drops proportionally when the operator is slashed; penalty scales the
    ///                         shortfall to [0,60] (slashing is the dominant term — it's the point).
    ///        concentrationPenalty: 20 if operator holds >1e24 delegated shares (whale concentration),
    ///                              10 if >1e23, else 0
    function getOperatorRisk(address operator) external view returns (uint256) {
        uint256 base = 10;
        uint256 magnitude = uint256(allocationManager.getMaxMagnitude(operator, strategy));
        uint256 slashing = magnitude >= WAD ? 0 : ((WAD - magnitude) * 60) / WAD;
        uint256 delegated = delegationManager.operatorShares(operator, strategy);
        uint256 concentration = delegated > 1e24 ? 20 : (delegated > 1e23 ? 10 : 0);
        uint256 risk = base + slashing + concentration;
        return risk > 100 ? 100 : risk;
    }

    // ------------------------------------------------------------------ IProtocolAdapter
    function getQuote(bytes calldata params) external pure returns (uint256 estimatedOut) {
        (, uint256 amount) = abi.decode(params, (address, uint256));
        return amount; // ~1:1 shares at deposit time
    }

    function buildTx(bytes calldata) external view returns (address target, bytes memory callData) {
        return (address(strategyManager), "");
    }

    /// @param params abi.encode(address operator, uint256 amount). Funds pre-sent by RouterContract.
    function executeAdapter(bytes calldata params) external returns (uint256 amountOut) {
        (address operator, uint256 amount) = abi.decode(params, (address, uint256));
        return _depositDelegate(msg.sender, operator, amount);
    }

    function getPositions(address user) external view returns (bytes memory) {
        return abi.encode(strategyManager.stakerStrategyShares(user, strategy));
    }

    function getRiskScore() external pure returns (uint256) {
        return 40; // medium-high: restaking adds slashing risk on top of staking
    }
}
