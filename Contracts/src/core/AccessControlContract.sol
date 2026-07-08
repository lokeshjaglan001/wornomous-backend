// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {AccessControlUpgradeable} from "@openzeppelin/contracts-upgradeable/access/AccessControlUpgradeable.sol";
import {PausableUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/PausableUpgradeable.sol";
import {UUPSUpgradeable} from "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {SafeExecution} from "../libraries/SafeExecution.sol";

/// @title AccessControlContract
/// @notice Central permissions, spending caps, session keys, and the timelock that every
///         admin action (including proxy upgrades) must pass through. All other Stage 1
///         contracts query this contract for authorization and global pause state.
contract AccessControlContract is
    Initializable,
    AccessControlUpgradeable,
    PausableUpgradeable,
    UUPSUpgradeable
{
    using ECDSA for bytes32;

    // ---------------------------------------------------------------------
    // Roles
    // ---------------------------------------------------------------------
    bytes32 public constant ADMIN_ROLE = keccak256("ADMIN_ROLE");
    bytes32 public constant EXECUTOR_ROLE = keccak256("EXECUTOR_ROLE");
    bytes32 public constant AI_AGENT_ROLE = keccak256("AI_AGENT_ROLE");
    bytes32 public constant AUTOMATION_ROLE = keccak256("AUTOMATION_ROLE");
    /// @dev Narrow dispute-module role: gates ONLY EscrowContract.extendDispute, so the dispute module
    ///      (PredictionMarket) never needs blanket ADMIN_ROLE (which reaches upgrade/pause/timelock).
    bytes32 public constant DISPUTE_ROLE = keccak256("DISPUTE_ROLE");

    /// @notice Base timelock delay applied to every proposed admin action.
    uint256 public constant TIMELOCK_DELAY = 2 days;

    // ---------------------------------------------------------------------
    // Types
    // ---------------------------------------------------------------------
    struct SpendingCap {
        uint256 cap; // max spend per window
        uint256 periodSeconds; // window length
        uint256 windowStart; // timestamp current window opened
        uint256 spentInWindow; // spend accumulated in current window
    }

    struct TimelockAction {
        bytes data; // optional self-call payload; empty = gating-only action
        uint256 executeAfter; // earliest execution timestamp
        bool executed;
    }

    // ---------------------------------------------------------------------
    // Storage
    // ---------------------------------------------------------------------
    mapping(address => SpendingCap) public spendingCaps;
    mapping(bytes4 => bytes32) public selectorRole; // function selector => required role
    mapping(bytes32 => TimelockAction) public timelockActions;
    mapping(bytes32 => bool) public executedActions; // actionId => executed (upgrade gating)

    // ---------------------------------------------------------------------
    // Events
    // ---------------------------------------------------------------------
    event SpendingCapSet(address indexed agent, uint256 cap, uint256 period);
    event SelectorRoleSet(bytes4 indexed selector, bytes32 role);
    event TimelockProposed(bytes32 indexed actionId, uint256 executeAfter);
    event TimelockExecuted(bytes32 indexed actionId);
    event GlobalPaused(address indexed by);
    event GlobalUnpaused(address indexed by);

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    /// @notice UUPS initializer. Grants DEFAULT_ADMIN_ROLE + ADMIN_ROLE to `admin`.
    function initialize(address admin) external initializer {
        if (admin == address(0)) revert SafeExecution.ZeroAddress();
        __AccessControl_init();
        __Pausable_init();
        __UUPSUpgradeable_init();

        _grantRole(DEFAULT_ADMIN_ROLE, admin);
        _grantRole(ADMIN_ROLE, admin);
        // The contract holds ADMIN_ROLE on itself so timelocked self-calls in
        // executeAfterTimelock can pass admin-gated setters (timelock-controller pattern).
        _grantRole(ADMIN_ROLE, address(this));
    }

    // ---------------------------------------------------------------------
    // Spending caps
    // ---------------------------------------------------------------------
    function setSpendingCap(address agent, uint256 cap, uint256 periodSeconds)
        external
        onlyRole(ADMIN_ROLE)
    {
        if (agent == address(0)) revert SafeExecution.ZeroAddress();
        if (periodSeconds == 0) revert SafeExecution.ZeroAmount();
        SpendingCap storage sc = spendingCaps[agent];
        sc.cap = cap;
        sc.periodSeconds = periodSeconds;
        sc.windowStart = block.timestamp;
        sc.spentInWindow = 0;
        emit SpendingCapSet(agent, cap, periodSeconds);
    }

    /// @notice Check `amount` against `agent`'s rolling-window spend. Records the spend and
    ///         returns true if within cap; returns false (no state change) if it would exceed.
    /// @dev If the agent has no cap configured (periodSeconds == 0) the agent is unrestricted.
    function checkSpendingCap(address agent, uint256 amount) external returns (bool) {
        SpendingCap storage sc = spendingCaps[agent];
        if (sc.periodSeconds == 0) {
            return true; // unrestricted agent
        }
        // Roll the window forward if it has elapsed.
        if (block.timestamp > sc.windowStart + sc.periodSeconds) {
            sc.windowStart = block.timestamp;
            sc.spentInWindow = 0;
        }
        if (sc.spentInWindow + amount > sc.cap) {
            return false;
        }
        sc.spentInWindow += amount;
        return true;
    }

    // ---------------------------------------------------------------------
    // Session keys
    // ---------------------------------------------------------------------
    /// @notice Verify `signature` over `messageHash` recovers to `expectedSigner`.
    function validateSessionKey(bytes calldata signature, bytes32 messageHash, address expectedSigner)
        external
        pure
        returns (bool)
    {
        if (expectedSigner == address(0)) return false;
        // The third tuple element (the errored bytes32) is intentionally discarded.
        // slither-disable-next-line unused-return
        (address recovered, ECDSA.RecoverError err,) = ECDSA.tryRecover(messageHash, signature);
        if (err != ECDSA.RecoverError.NoError) return false;
        return recovered == expectedSigner;
    }

    // ---------------------------------------------------------------------
    // Selector-based authorization
    // ---------------------------------------------------------------------
    function setSelectorRole(bytes4 selector, bytes32 role) external onlyRole(ADMIN_ROLE) {
        selectorRole[selector] = role;
        emit SelectorRoleSet(selector, role);
    }

    /// @notice True if `caller` holds the role mapped to `selector`. If no role is mapped,
    ///         the selector is admin-gated by default (fail closed).
    function isAuthorized(address caller, bytes4 selector) external view returns (bool) {
        bytes32 role = selectorRole[selector];
        if (role == bytes32(0)) {
            return hasRole(ADMIN_ROLE, caller); // default: admin-only
        }
        return hasRole(role, caller);
    }

    // ---------------------------------------------------------------------
    // Timelock
    // ---------------------------------------------------------------------
    function proposeAdminAction(bytes32 actionId, bytes calldata data) external onlyRole(ADMIN_ROLE) {
        TimelockAction storage a = timelockActions[actionId];
        if (a.executeAfter != 0 && !a.executed) revert SafeExecution.Unauthorized(msg.sender);
        a.data = data;
        a.executeAfter = block.timestamp + TIMELOCK_DELAY;
        a.executed = false;
        emit TimelockProposed(actionId, a.executeAfter);
    }

    /// @notice Execute a proposed action once its delay has elapsed. If `data` is non-empty it is
    ///         low-level called against this contract; empty data marks a gating-only action
    ///         (e.g. authorizing a proxy upgrade) as executed.
    function executeAfterTimelock(bytes32 actionId) external onlyRole(ADMIN_ROLE) {
        TimelockAction storage a = timelockActions[actionId];
        if (a.executeAfter == 0) revert SafeExecution.Unauthorized(msg.sender);
        if (a.executed) revert SafeExecution.Unauthorized(msg.sender);
        if (block.timestamp < a.executeAfter) {
            revert SafeExecution.DeadlineExceeded(a.executeAfter, block.timestamp);
        }
        a.executed = true;
        executedActions[actionId] = true;

        if (a.data.length > 0) {
            (bool ok,) = address(this).call(a.data);
            if (!ok) revert SafeExecution.Unauthorized(address(this));
        }
        emit TimelockExecuted(actionId);
    }

    function isActionExecuted(bytes32 actionId) external view returns (bool) {
        return executedActions[actionId];
    }

    // ---------------------------------------------------------------------
    // Global pause
    // ---------------------------------------------------------------------
    function pauseGlobal() external onlyRole(ADMIN_ROLE) {
        _pause();
        emit GlobalPaused(msg.sender);
    }

    function unpauseGlobal() external onlyRole(ADMIN_ROLE) {
        _unpause();
        emit GlobalUnpaused(msg.sender);
    }

    // ---------------------------------------------------------------------
    // UUPS upgrade authorization (ADMIN_ROLE + timelock-gated)
    // ---------------------------------------------------------------------
    function _authorizeUpgrade(address newImplementation) internal view override onlyRole(ADMIN_ROLE) {
        bytes32 actionId = keccak256(abi.encode("UPGRADE", address(this), newImplementation));
        if (!executedActions[actionId]) revert SafeExecution.Unauthorized(msg.sender);
    }

    uint256[45] private __gap;
}
