// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {ReentrancyGuardUpgradeable} from
    "@openzeppelin/contracts-upgradeable/utils/ReentrancyGuardUpgradeable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {WORNOMOUSBase} from "./WORNOMOUSBase.sol";
import {SafeExecution} from "../libraries/SafeExecution.sol";

/// @title SettlementContract
/// @notice Finalizes payouts via a strict pull-payment pattern. `distribute` only credits
///         internal claimable balances; `claim` is the sole token-moving path and zeroes the
///         balance BEFORE transferring (reentrancy-safe).
contract SettlementContract is Initializable, WORNOMOUSBase, ReentrancyGuardUpgradeable {
    using SafeERC20 for IERC20;

    /// @notice Payout token for a given settlement id. Set on first distribute.
    mapping(bytes32 => address) public payoutToken;
    /// @notice claimable[user][id] => amount owed.
    mapping(address => mapping(bytes32 => uint256)) public claimable;

    event PayoutComputed(bytes32 indexed id);
    event Distributed(bytes32 indexed id, bytes32 batchHash);
    event Claimed(address indexed user, bytes32 indexed id, uint256 amount);

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    function initialize(address accessControl_) external initializer {
        __WORNOMOUSBase_init(accessControl_);
        __ReentrancyGuard_init();
    }

    /// @notice Stage 1: validation pass-through. Stage 2 extends with LMSR/position computation.
    function computePayout(bytes32 id, address[] calldata users, uint256[] calldata amounts)
        external
        view
        returns (address[] memory, uint256[] memory)
    {
        if (users.length != amounts.length) revert SafeExecution.Unauthorized(msg.sender);
        for (uint256 i; i < amounts.length; ++i) {
            if (amounts[i] == 0) revert SafeExecution.ZeroAmount();
        }
        // `id` reserved for Stage 2 market-specific computation; validated only in Stage 1.
        return (users, amounts);
    }

    /// @notice Credit claimable balances for a batch. Emits a single event with a batch hash for
    ///         off-chain reconciliation (gas-cheaper than per-user events).
    function distribute(bytes32 id, address token, address[] calldata users, uint256[] calldata amounts)
        external
        nonReentrant
        onlyACRole(accessControl.EXECUTOR_ROLE())
    {
        if (users.length != amounts.length) revert SafeExecution.Unauthorized(msg.sender);
        if (token == address(0)) revert SafeExecution.ZeroAddress();

        address existing = payoutToken[id];
        if (existing == address(0)) {
            payoutToken[id] = token;
        } else if (existing != token) {
            revert SafeExecution.Unauthorized(msg.sender); // id is bound to one token
        }

        for (uint256 i; i < users.length; ++i) {
            if (amounts[i] == 0) revert SafeExecution.ZeroAmount();
            claimable[users[i]][id] += amounts[i];
        }
        emit Distributed(id, keccak256(abi.encode(id, token, users, amounts)));
    }

    /// @notice Claim owed funds. Zeroes the balance BEFORE transferring (critical ordering).
    function claim(bytes32 id) external nonReentrant returns (uint256 amount) {
        amount = claimable[msg.sender][id];
        if (amount == 0) revert SafeExecution.ZeroAmount();
        claimable[msg.sender][id] = 0; // effect BEFORE interaction — blocks reentrant double-spend
        IERC20(payoutToken[id]).safeTransfer(msg.sender, amount);
        emit Claimed(msg.sender, id, amount);
    }

    function getClaimable(address user, bytes32 id) external view returns (uint256) {
        return claimable[user][id];
    }

    uint256[47] private __gap;
}
