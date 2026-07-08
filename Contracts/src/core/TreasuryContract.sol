// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {ReentrancyGuardUpgradeable} from
    "@openzeppelin/contracts-upgradeable/utils/ReentrancyGuardUpgradeable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {WORNOMOUSBase} from "./WORNOMOUSBase.sol";
import {SafeExecution} from "../libraries/SafeExecution.sol";

/// @title TreasuryContract
/// @notice Org/DAO fund management with policy-gated, multi-sig-gated withdrawals.
/// @dev Uses a lightweight internal M-of-N confirmation scheme to avoid an external Safe
///      dependency in Stage 1. The external interface is stable, so this can be swapped for a
///      Gnosis Safe integration later without changing callers.
contract TreasuryContract is Initializable, WORNOMOUSBase, ReentrancyGuardUpgradeable {
    using SafeERC20 for IERC20;

    struct Withdrawal {
        address token; // address(0) => native
        address to;
        uint256 amount;
        uint256 unlockTime;
        uint256 confirmationCount;
        bool executed;
        bool cancelled;
        bool exists;
    }

    struct PolicyParams {
        uint256 maxSingleWithdrawal;
        uint256 rebalanceThresholdBps;
        bool active;
    }

    uint256 public multiSigThresholdAmount; // withdrawals >= this need requiredConfirmations
    uint256 public requiredConfirmations;
    uint256 private _withdrawalNonce;

    mapping(bytes32 => Withdrawal) public withdrawals;
    mapping(bytes32 => mapping(address => bool)) public confirmations;
    mapping(bytes32 => PolicyParams) public policies;

    event Deposited(address indexed from, address token, uint256 amount);
    event WithdrawalScheduled(bytes32 indexed withdrawalId, address to, uint256 amount, uint256 unlockTime);
    event WithdrawalConfirmed(bytes32 indexed withdrawalId, address indexed confirmer);
    event WithdrawalExecuted(bytes32 indexed withdrawalId);
    event WithdrawalCancelled(bytes32 indexed withdrawalId);
    event PolicySet(bytes32 indexed policyId);
    event PolicyExecuted(bytes32 indexed policyId);

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    function initialize(address accessControl_, uint256 multiSigThresholdAmount_, uint256 requiredConfirmations_)
        external
        initializer
    {
        __WORNOMOUSBase_init(accessControl_);
        __ReentrancyGuard_init();
        multiSigThresholdAmount = multiSigThresholdAmount_;
        requiredConfirmations = requiredConfirmations_;
    }

    // ---------------------------------------------------------------------
    // Deposits
    // ---------------------------------------------------------------------
    function depositERC20(address token, uint256 amount) external nonReentrant {
        if (amount == 0) revert SafeExecution.ZeroAmount();
        if (token == address(0)) revert SafeExecution.ZeroAddress();
        IERC20(token).safeTransferFrom(msg.sender, address(this), amount);
        emit Deposited(msg.sender, token, amount);
    }

    function deposit() external payable {
        emit Deposited(msg.sender, address(0), msg.value);
    }

    // ---------------------------------------------------------------------
    // Withdrawals (timelock + optional multi-sig)
    // ---------------------------------------------------------------------
    function scheduleWithdrawal(address token, address to, uint256 amount, uint256 unlockTime)
        external
        onlyACRole(accessControl.ADMIN_ROLE())
        returns (bytes32 withdrawalId)
    {
        if (to == address(0)) revert SafeExecution.ZeroAddress();
        if (amount == 0) revert SafeExecution.ZeroAmount();
        withdrawalId = keccak256(abi.encode(token, to, amount, unlockTime, ++_withdrawalNonce));
        withdrawals[withdrawalId] = Withdrawal({
            token: token,
            to: to,
            amount: amount,
            unlockTime: unlockTime,
            confirmationCount: 0,
            executed: false,
            cancelled: false,
            exists: true
        });
        emit WithdrawalScheduled(withdrawalId, to, amount, unlockTime);
    }

    function confirmWithdrawal(bytes32 withdrawalId) external onlyACRole(accessControl.ADMIN_ROLE()) {
        Withdrawal storage w = withdrawals[withdrawalId];
        if (!w.exists || w.executed || w.cancelled) revert SafeExecution.Unauthorized(msg.sender);
        if (confirmations[withdrawalId][msg.sender]) revert SafeExecution.Unauthorized(msg.sender);
        confirmations[withdrawalId][msg.sender] = true;
        w.confirmationCount += 1;
        emit WithdrawalConfirmed(withdrawalId, msg.sender);
    }

    function executeWithdrawal(bytes32 withdrawalId) external nonReentrant {
        Withdrawal storage w = withdrawals[withdrawalId];
        if (!w.exists || w.executed || w.cancelled) revert SafeExecution.Unauthorized(msg.sender);
        if (block.timestamp < w.unlockTime) {
            revert SafeExecution.DeadlineExceeded(w.unlockTime, block.timestamp);
        }
        if (w.amount >= multiSigThresholdAmount && w.confirmationCount < requiredConfirmations) {
            revert SafeExecution.Unauthorized(msg.sender);
        }
        w.executed = true; // effect before interaction (replay protection)

        if (w.token == address(0)) {
            (bool ok,) = w.to.call{value: w.amount}("");
            if (!ok) revert SafeExecution.InsufficientBalance(address(this).balance, w.amount);
        } else {
            IERC20(w.token).safeTransfer(w.to, w.amount);
        }
        emit WithdrawalExecuted(withdrawalId);
    }

    function cancelWithdrawal(bytes32 withdrawalId) external onlyACRole(accessControl.ADMIN_ROLE()) {
        Withdrawal storage w = withdrawals[withdrawalId];
        if (!w.exists || w.executed || w.cancelled) revert SafeExecution.Unauthorized(msg.sender);
        w.cancelled = true;
        emit WithdrawalCancelled(withdrawalId);
    }

    // ---------------------------------------------------------------------
    // Policies (stored now, automation-driven later)
    // ---------------------------------------------------------------------
    function setPolicy(bytes32 policyId, PolicyParams calldata params)
        external
        onlyACRole(accessControl.ADMIN_ROLE())
    {
        policies[policyId] = params;
        emit PolicySet(policyId);
    }

    function executePolicy(bytes32 policyId) external onlyACRole(accessControl.AUTOMATION_ROLE()) {
        if (!policies[policyId].active) revert SafeExecution.Unauthorized(msg.sender);
        // Stage 1: policy execution is a no-op hook emitting an event for off-chain automation.
        emit PolicyExecuted(policyId);
    }

    uint256[45] private __gap;
}
