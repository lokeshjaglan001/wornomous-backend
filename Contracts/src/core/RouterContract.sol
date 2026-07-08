// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {ReentrancyGuardUpgradeable} from
    "@openzeppelin/contracts-upgradeable/utils/ReentrancyGuardUpgradeable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {WORNOMOUSBase} from "./WORNOMOUSBase.sol";
import {IRegistry} from "../interfaces/IRegistry.sol";
import {IProtocolAdapter} from "../interfaces/IProtocolAdapter.sol";
import {SafeExecution} from "../libraries/SafeExecution.sol";

/// @title RouterContract
/// @notice Single entry point for all WORNOMOUS execution (swap / bridge / multi-step).
///         Highest-risk Stage 1 contract: every state-changing external fn is `nonReentrant`
///         and follows checks-effects-interactions.
///
/// @dev Atomicity model:
///      - `executeSwap` / `executeMultiStep` are ATOMIC — any adapter failure reverts the whole
///        tx (no partial state). Fits synchronous, same-tx settlement.
///      - `executeBridge` is ASYNC — bridges settle on the destination chain later, so a failed
///        initiation is *recorded* (not reverted) so `retryFailedExecution` can re-attempt it.
contract RouterContract is Initializable, WORNOMOUSBase, ReentrancyGuardUpgradeable {
    using SafeERC20 for IERC20;

    struct SwapParams {
        bytes32 protocolId;
        address tokenIn;
        address tokenOut;
        uint256 amountIn;
        uint256 minAmountOut;
        uint256 deadline;
        bytes adapterCalldata;
    }

    struct BridgeParams {
        bytes32 protocolId;
        address token;
        uint256 amount;
        uint256 dstChainId;
        address recipient;
        uint256 deadline;
        bytes adapterCalldata;
    }

    struct Step {
        bytes32 protocolId;
        bytes callData;
    }

    struct FailedExecution {
        address user;
        bytes32 protocolId;
        address token;
        uint256 amount;
        bytes adapterCalldata;
        bool retried;
        bool exists;
    }

    IRegistry public registry;
    uint256 public maxSlippageBps; // default slippage bound used when caller passes minAmountOut == 0
    uint256 private _nonce;

    mapping(bytes32 => FailedExecution) public failedExecutions;

    uint256 internal constant BPS = 10_000;

    event ExecutionStarted(bytes32 indexed executionId, address indexed user, bytes32 protocolId);
    event ExecutionCompleted(bytes32 indexed executionId, uint256 amountOut);
    event ExecutionFailed(bytes32 indexed executionId, string reason);
    event ExecutionRetried(bytes32 indexed executionId);
    event SlippageBoundSet(uint256 maxBps);

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    function initialize(address accessControl_, address registry_) external initializer {
        __WORNOMOUSBase_init(accessControl_);
        __ReentrancyGuard_init();
        if (registry_ == address(0)) revert SafeExecution.ZeroAddress();
        registry = IRegistry(registry_);
        maxSlippageBps = 300; // 3% default
    }

    // ---------------------------------------------------------------------
    // Swap (atomic)
    // ---------------------------------------------------------------------
    function executeSwap(SwapParams calldata params)
        external
        nonReentrant
        whenNotPausedGlobal
        returns (uint256 amountOut)
    {
        if (params.amountIn == 0) revert SafeExecution.ZeroAmount();
        // AI agents are spend-capped; human/executor callers are not.
        if (accessControl.hasRole(accessControl.AI_AGENT_ROLE(), msg.sender)) {
            if (!accessControl.checkSpendingCap(msg.sender, params.amountIn)) {
                revert SafeExecution.Unauthorized(msg.sender);
            }
        }
        SafeExecution.checkDeadline(params.deadline);

        address adapter = registry.getAdapter(params.protocolId); // reverts if not active
        bytes32 executionId = _nextId(msg.sender, params.protocolId);
        emit ExecutionStarted(executionId, msg.sender, params.protocolId);

        // Pull input from caller, forward to adapter.
        IERC20(params.tokenIn).safeTransferFrom(msg.sender, address(this), params.amountIn);
        IERC20(params.tokenIn).safeTransfer(adapter, params.amountIn);

        uint256 balBefore = IERC20(params.tokenOut).balanceOf(address(this));

        // Interaction — atomic: an adapter revert bubbles up and reverts the whole tx.
        // Adapter return is intentionally unused; realised output = tokenOut balance delta.
        // slither-disable-next-line unused-return
        try IProtocolAdapter(adapter).executeAdapter(params.adapterCalldata) returns (uint256) {
            uint256 received = IERC20(params.tokenOut).balanceOf(address(this)) - balBefore;

            uint256 minOut = params.minAmountOut;
            if (minOut == 0) {
                // Derive a floor from the adapter's own quote and the default slippage bound.
                uint256 quoted = IProtocolAdapter(adapter).getQuote(params.adapterCalldata);
                minOut = (quoted * (BPS - maxSlippageBps)) / BPS;
            }
            SafeExecution.checkSlippage(received, minOut); // reverts top-level on shortfall

            IERC20(params.tokenOut).safeTransfer(msg.sender, received);
            emit ExecutionCompleted(executionId, received);
            return received;
        } catch Error(string memory reason) {
            emit ExecutionFailed(executionId, reason);
            revert SafeExecution.Unauthorized(adapter);
        } catch {
            emit ExecutionFailed(executionId, "adapter execution failed");
            revert SafeExecution.Unauthorized(adapter);
        }
    }

    // ---------------------------------------------------------------------
    // Bridge (async, retryable)
    // ---------------------------------------------------------------------
    function executeBridge(BridgeParams calldata params)
        external
        nonReentrant
        whenNotPausedGlobal
        returns (bytes32 executionId)
    {
        if (params.amount == 0) revert SafeExecution.ZeroAmount();
        if (accessControl.hasRole(accessControl.AI_AGENT_ROLE(), msg.sender)) {
            if (!accessControl.checkSpendingCap(msg.sender, params.amount)) {
                revert SafeExecution.Unauthorized(msg.sender);
            }
        }
        SafeExecution.checkDeadline(params.deadline);

        address adapter = registry.getAdapter(params.protocolId);
        executionId = _nextId(msg.sender, params.protocolId);
        emit ExecutionStarted(executionId, msg.sender, params.protocolId);

        IERC20(params.token).safeTransferFrom(msg.sender, address(this), params.amount);

        // Async: forward+execute atomically via a self-call so a failed initiation rolls back the
        // fund transfer (leaving them in the router) and is recorded for retry instead of reverting.
        // slither-disable-next-line unused-return
        try this.forwardAndExecute(adapter, params.token, params.amount, params.adapterCalldata) returns (uint256) {
            emit ExecutionCompleted(executionId, params.amount);
        } catch {
            failedExecutions[executionId] = FailedExecution({
                user: msg.sender,
                protocolId: params.protocolId,
                token: params.token,
                amount: params.amount,
                adapterCalldata: params.adapterCalldata,
                retried: false,
                exists: true
            });
            emit ExecutionFailed(executionId, "bridge initiation failed");
        }
    }

    // ---------------------------------------------------------------------
    // Multi-step (atomic sequence)
    // ---------------------------------------------------------------------
    function executeMultiStep(Step[] calldata steps)
        external
        nonReentrant
        whenNotPausedGlobal
        returns (bytes32 executionId)
    {
        if (steps.length == 0) revert SafeExecution.ZeroAmount();
        executionId = _nextId(msg.sender, steps[0].protocolId);
        emit ExecutionStarted(executionId, msg.sender, steps[0].protocolId);

        // Stage 1: simple atomic sequencing. Any step revert reverts the whole tx.
        // TODO(Stage 2+): cross-step compensation / saga rollback for partial failures.
        for (uint256 i; i < steps.length; ++i) {
            address adapter = registry.getAdapter(steps[i].protocolId);
            // Per-step output is not aggregated in Stage 1; a step revert reverts the whole tx.
            // slither-disable-next-line unused-return,calls-loop
            IProtocolAdapter(adapter).executeAdapter(steps[i].callData);
        }
        emit ExecutionCompleted(executionId, steps.length);
    }

    // ---------------------------------------------------------------------
    // Retry (bridge failures only)
    // ---------------------------------------------------------------------
    function retryFailedExecution(bytes32 executionId) external nonReentrant whenNotPausedGlobal {
        FailedExecution storage fe = failedExecutions[executionId];
        if (!fe.exists) revert SafeExecution.ZeroAddress();
        if (fe.retried) revert SafeExecution.Unauthorized(msg.sender);
        fe.retried = true; // effect before interaction

        address adapter = registry.getAdapter(fe.protocolId);
        // Funds sit in the router from the original (rolled-back) attempt; forward+execute again.
        // slither-disable-next-line unused-return
        this.forwardAndExecute(adapter, fe.token, fe.amount, fe.adapterCalldata); // reverts tx if it fails again
        emit ExecutionRetried(executionId);
    }

    /// @notice Self-only helper: forward `amount` of `token` to `adapter` and execute, atomically.
    ///         Isolating this in an external call lets `executeBridge` roll back the transfer on
    ///         failure while recording the attempt for retry.
    function forwardAndExecute(address adapter, address token, uint256 amount, bytes calldata data)
        external
        returns (uint256)
    {
        if (msg.sender != address(this)) revert SafeExecution.Unauthorized(msg.sender);
        IERC20(token).safeTransfer(adapter, amount);
        return IProtocolAdapter(adapter).executeAdapter(data);
    }

    // ---------------------------------------------------------------------
    // Simulation (view)
    // ---------------------------------------------------------------------
    /// @notice Static-call an adapter's quote path. `callData` = abi.encode(protocolId, adapterParams).
    function simulateExecution(bytes calldata callData)
        external
        view
        returns (bool success, uint256 estimatedOut)
    {
        (bytes32 protocolId, bytes memory adapterParams) = abi.decode(callData, (bytes32, bytes));
        address adapter = registry.getAdapter(protocolId);
        (success, estimatedOut) = _staticQuote(adapter, adapterParams);
    }

    function _staticQuote(address adapter, bytes memory adapterParams)
        private
        view
        returns (bool, uint256)
    {
        (bool ok, bytes memory ret) = adapter.staticcall(
            abi.encodeWithSelector(IProtocolAdapter.getQuote.selector, adapterParams)
        );
        if (!ok || ret.length < 32) return (false, 0);
        return (true, abi.decode(ret, (uint256)));
    }

    // ---------------------------------------------------------------------
    // Admin
    // ---------------------------------------------------------------------
    function setSlippageBound(uint256 maxBps) external onlyACRole(accessControl.ADMIN_ROLE()) {
        if (maxBps > BPS) revert SafeExecution.SlippageExceeded(BPS, maxBps);
        maxSlippageBps = maxBps;
        emit SlippageBoundSet(maxBps);
    }

    function _nextId(address user, bytes32 protocolId) private returns (bytes32) {
        return keccak256(abi.encode(user, protocolId, block.timestamp, ++_nonce));
    }

    uint256[44] private __gap;
}
