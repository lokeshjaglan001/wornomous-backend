// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {ReentrancyGuardUpgradeable} from
    "@openzeppelin/contracts-upgradeable/utils/ReentrancyGuardUpgradeable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {WORNOMOUSBase} from "./WORNOMOUSBase.sol";
import {SafeExecution} from "../libraries/SafeExecution.sol";

/// @title EscrowContract
/// @notice Temporary custody for bridging windows (Stage 1) and prediction-market dispute
///         periods (Stage 2). An explicit status enum prevents double-release / double-refund.
contract EscrowContract is Initializable, WORNOMOUSBase, ReentrancyGuardUpgradeable {
    using SafeERC20 for IERC20;

    enum Status {
        None,
        Locked,
        Released,
        Refunded
    }

    struct Escrow {
        address depositor;
        address recipient;
        address token;
        uint256 amount;
        bytes32 unlockCondition;
        uint256 timeoutTimestamp;
        Status status;
    }

    mapping(bytes32 => Escrow) public escrows;

    event Locked(bytes32 indexed escrowId, address indexed depositor, address token, uint256 amount);
    event Released(bytes32 indexed escrowId, address indexed recipient);
    event Refunded(bytes32 indexed escrowId, address indexed depositor);
    event DisputeExtended(bytes32 indexed escrowId, uint256 newDeadline);

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    function initialize(address accessControl_) external initializer {
        __WORNOMOUSBase_init(accessControl_);
        __ReentrancyGuard_init();
    }

    /// @notice Lock `amount` of `token` under `escrowId`, releasable to `recipient` once the
    ///         unlock condition is confirmed, or refundable to depositor after `timeoutTimestamp`.
    function lock(
        bytes32 escrowId,
        address token,
        address recipient,
        uint256 amount,
        bytes32 unlockCondition,
        uint256 timeoutTimestamp
    ) external nonReentrant whenNotPausedGlobal {
        if (amount == 0) revert SafeExecution.ZeroAmount();
        if (recipient == address(0) || token == address(0)) revert SafeExecution.ZeroAddress();
        if (escrows[escrowId].status != Status.None) revert SafeExecution.Unauthorized(msg.sender);

        escrows[escrowId] = Escrow({
            depositor: msg.sender,
            recipient: recipient,
            token: token,
            amount: amount,
            unlockCondition: unlockCondition,
            timeoutTimestamp: timeoutTimestamp,
            status: Status.Locked
        });

        IERC20(token).safeTransferFrom(msg.sender, address(this), amount);
        emit Locked(escrowId, msg.sender, token, amount);
    }

    /// @notice Release escrowed funds to the recipient. Restricted to AUTOMATION_ROLE — the
    ///         off-chain Execution Engine confirming the unlock condition is satisfied.
    function release(bytes32 escrowId)
        external
        nonReentrant
        onlyACRole(accessControl.AUTOMATION_ROLE())
    {
        Escrow storage e = escrows[escrowId];
        if (e.status != Status.Locked) revert SafeExecution.Unauthorized(msg.sender);
        e.status = Status.Released; // effect before interaction
        IERC20(e.token).safeTransfer(e.recipient, e.amount);
        emit Released(escrowId, e.recipient);
    }

    /// @notice Refund to the original depositor after the timeout elapses.
    function refund(bytes32 escrowId) external nonReentrant {
        Escrow storage e = escrows[escrowId];
        if (e.status != Status.Locked) revert SafeExecution.Unauthorized(msg.sender);
        if (block.timestamp < e.timeoutTimestamp) {
            revert SafeExecution.DeadlineExceeded(e.timeoutTimestamp, block.timestamp);
        }
        e.status = Status.Refunded; // effect before interaction
        IERC20(e.token).safeTransfer(e.depositor, e.amount);
        emit Refunded(escrowId, e.depositor);
    }

    /// @notice Extend the timeout (dispute window). Gated by the narrow DISPUTE_ROLE (held by the
    ///         dispute module, e.g. PredictionMarket) — NOT blanket ADMIN_ROLE, so the dispute module
    ///         cannot reach upgrade/pause/timelock paths.
    function extendDispute(bytes32 escrowId, uint256 newDeadline)
        external
        onlyACRole(accessControl.DISPUTE_ROLE())
    {
        Escrow storage e = escrows[escrowId];
        if (e.status != Status.Locked) revert SafeExecution.Unauthorized(msg.sender);
        if (newDeadline <= e.timeoutTimestamp) revert SafeExecution.DeadlineExceeded(newDeadline, e.timeoutTimestamp);
        e.timeoutTimestamp = newDeadline;
        emit DisputeExtended(escrowId, newDeadline);
    }

    function getEscrowStatus(bytes32 escrowId) external view returns (uint8) {
        return uint8(escrows[escrowId].status);
    }

    uint256[48] private __gap;
}
