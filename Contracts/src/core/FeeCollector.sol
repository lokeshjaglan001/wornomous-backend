// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {ReentrancyGuardUpgradeable} from
    "@openzeppelin/contracts-upgradeable/utils/ReentrancyGuardUpgradeable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {WORNOMOUSBase} from "./WORNOMOUSBase.sol";
import {IRegistry} from "../interfaces/IRegistry.sol";
import {SafeExecution} from "../libraries/SafeExecution.sol";

/// @title FeeCollector
/// @notice Central, on-chain-enforceable fee accounting. Kept deliberately gas-cheap since it is
///         touched on every execution.
contract FeeCollector is Initializable, WORNOMOUSBase, ReentrancyGuardUpgradeable {
    using SafeERC20 for IERC20;

    uint256 public constant MAX_FEE_BPS = 1000; // 10% hard cap
    uint256 internal constant BPS = 10_000;

    address public treasuryAddress;
    IRegistry public registry;

    mapping(bytes32 => uint256) public feeSchedule; // moduleId => bps
    mapping(address => uint256) public accumulatedFees; // token => amount
    mapping(address => bool) public authorizedCollectors; // core-contract allowlist

    event FeeCollected(bytes32 indexed sourceModule, address indexed token, uint256 amount);
    event FeesDistributed(address indexed token, uint256 totalAmount);
    event FeeScheduleUpdated(bytes32 indexed moduleId, uint256 bps);
    event CollectorAuthorized(address indexed collector, bool allowed);

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    function initialize(address accessControl_, address treasury_) external initializer {
        __WORNOMOUSBase_init(accessControl_);
        __ReentrancyGuard_init();
        if (treasury_ == address(0)) revert SafeExecution.ZeroAddress();
        treasuryAddress = treasury_;
    }

    // ---------------------------------------------------------------------
    // Config
    // ---------------------------------------------------------------------
    function setFeeSchedule(bytes32 moduleId, uint256 bps) external onlyACRole(accessControl.ADMIN_ROLE()) {
        if (bps > MAX_FEE_BPS) revert SafeExecution.SlippageExceeded(MAX_FEE_BPS, bps);
        feeSchedule[moduleId] = bps;
        emit FeeScheduleUpdated(moduleId, bps);
    }

    function getFeeSchedule(bytes32 moduleId) external view returns (uint256) {
        return feeSchedule[moduleId];
    }

    function setRegistry(address registry_) external onlyACRole(accessControl.ADMIN_ROLE()) {
        registry = IRegistry(registry_);
    }

    function setAuthorizedCollector(address collector, bool allowed)
        external
        onlyACRole(accessControl.ADMIN_ROLE())
    {
        authorizedCollectors[collector] = allowed;
        emit CollectorAuthorized(collector, allowed);
    }

    // ---------------------------------------------------------------------
    // Collection
    // ---------------------------------------------------------------------
    /// @notice Pull `amount` of `token` from the calling adapter/core contract into the collector.
    function collectFee(bytes32 sourceModule, address token, uint256 amount) external nonReentrant {
        if (amount == 0) revert SafeExecution.ZeroAmount();
        bool ok = authorizedCollectors[msg.sender]
            || (address(registry) != address(0) && registry.isApprovedAdapter(msg.sender));
        if (!ok) revert SafeExecution.Unauthorized(msg.sender);

        IERC20(token).safeTransferFrom(msg.sender, address(this), amount);
        accumulatedFees[token] += amount;
        emit FeeCollected(sourceModule, token, amount);
    }

    // ---------------------------------------------------------------------
    // Distribution
    // ---------------------------------------------------------------------
    function distributeFees(address token, address[] calldata recipients, uint256[] calldata sharesBps)
        external
        nonReentrant
        onlyACRole(accessControl.ADMIN_ROLE())
    {
        if (recipients.length != sharesBps.length) revert SafeExecution.Unauthorized(msg.sender);
        uint256 total = accumulatedFees[token];
        if (total == 0) revert SafeExecution.ZeroAmount();

        uint256 sumBps = 0;
        for (uint256 i; i < sharesBps.length; ++i) {
            sumBps += sharesBps[i];
        }
        if (sumBps != BPS) revert SafeExecution.SlippageExceeded(BPS, sumBps);

        accumulatedFees[token] = 0; // effect before interaction

        uint256 distributed = 0;
        for (uint256 i; i < recipients.length; ++i) {
            uint256 share = (i == recipients.length - 1)
                ? total - distributed // last recipient absorbs rounding dust
                : (total * sharesBps[i]) / BPS;
            distributed += share;
            IERC20(token).safeTransfer(recipients[i], share);
        }
        emit FeesDistributed(token, total);
    }

    /// @notice Sweep accumulated fees to the treasury. Callable only by the registered treasury.
    function withdrawAccumulatedFees(address token, address to) external nonReentrant {
        if (msg.sender != treasuryAddress) revert SafeExecution.Unauthorized(msg.sender);
        uint256 amount = accumulatedFees[token];
        if (amount == 0) revert SafeExecution.ZeroAmount();
        accumulatedFees[token] = 0;
        IERC20(token).safeTransfer(to, amount);
        emit FeesDistributed(token, amount);
    }

    uint256[44] private __gap;
}
