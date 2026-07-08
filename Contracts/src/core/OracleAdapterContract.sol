// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {ReentrancyGuardUpgradeable} from
    "@openzeppelin/contracts-upgradeable/utils/ReentrancyGuardUpgradeable.sol";

import {WORNOMOUSBase} from "./WORNOMOUSBase.sol";
import {IOracleProvider} from "../interfaces/IOracleProvider.sol";
import {SafeExecution} from "../libraries/SafeExecution.sol";

interface IPredictionMarketResolve {
    function resolveMarket(bytes32 marketId, uint8 winningOutcome) external;
}

/// @title OracleAdapterContract
/// @notice Normalizes external oracle results (UMA / Chainlink / custom) into one interface that
///         PredictionMarketContract consumes identically. Provider-agnostic: one `IOracleProvider`
///         is registered per market. UMA's assertion+dispute-window model is the primary target for
///         Stage 2 (mirrors EscrowContract's dispute extension); Chainlink is a Stage 3 candidate.
contract OracleAdapterContract is Initializable, WORNOMOUSBase, ReentrancyGuardUpgradeable {
    address public registry;
    address public predictionMarket; // the single trusted caller of requestResolution

    mapping(bytes32 => address) public oracleSource; // marketId => provider
    mapping(bytes32 => bool) public resolutionRequested;
    mapping(bytes32 => uint256) public disputeDeadline; // for custom (non-UMA) sources

    event OracleSourceSet(bytes32 indexed marketId, address indexed provider);
    event ResolutionRequested(bytes32 indexed marketId, bytes oracleQuery);
    event ResultReceived(bytes32 indexed marketId, uint8 winningOutcome);
    event PredictionMarketSet(address indexed predictionMarket);

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    function initialize(address accessControl_, address registry_) external initializer {
        __WORNOMOUSBase_init(accessControl_);
        __ReentrancyGuard_init();
        registry = registry_; // reserved for provider-registry lookups in later stages
    }

    /// @notice Wire the trusted PredictionMarketContract. ADMIN only.
    function setPredictionMarket(address pm) external onlyACRole(accessControl.ADMIN_ROLE()) {
        if (pm == address(0)) revert SafeExecution.ZeroAddress();
        predictionMarket = pm;
        emit PredictionMarketSet(pm);
    }

    /// @notice Register the oracle provider for a market. ADMIN only; validates the marker fn.
    function setOracleSource(bytes32 marketId, address oracleProvider)
        external
        onlyACRole(accessControl.ADMIN_ROLE())
    {
        if (oracleProvider == address(0)) revert SafeExecution.ZeroAddress();
        if (oracleProvider.code.length == 0 || !IOracleProvider(oracleProvider).isOracleProvider()) {
            revert SafeExecution.ZeroAddress();
        }
        oracleSource[marketId] = oracleProvider;
        emit OracleSourceSet(marketId, oracleProvider);
    }

    /// @notice Forward a resolution request to the market's provider. Only the trusted PM may call.
    function requestResolution(bytes32 marketId, bytes calldata oracleQuery) external nonReentrant {
        if (msg.sender != predictionMarket) revert SafeExecution.Unauthorized(msg.sender);
        if (resolutionRequested[marketId]) revert SafeExecution.Unauthorized(msg.sender); // no duplicates
        address provider = oracleSource[marketId];
        if (provider == address(0)) revert SafeExecution.ZeroAddress();

        resolutionRequested[marketId] = true;
        IOracleProvider(provider).requestResolution(marketId, oracleQuery);
        emit ResolutionRequested(marketId, oracleQuery);
    }

    /// @notice Callback from the market's registered provider with the resolved outcome. Only that
    ///         exact provider address may call.
    function receiveResult(bytes32 marketId, bytes calldata result) external nonReentrant {
        if (msg.sender != oracleSource[marketId]) revert SafeExecution.Unauthorized(msg.sender);
        uint8 winningOutcome = abi.decode(result, (uint8));
        IPredictionMarketResolve(predictionMarket).resolveMarket(marketId, winningOutcome);
        emit ResultReceived(marketId, winningOutcome);
    }

    /// @notice Dispute-window check: delegate to the provider (UMA), else use internal deadline.
    function isDisputeWindowOpen(bytes32 marketId) external view returns (bool) {
        address provider = oracleSource[marketId];
        if (provider != address(0)) {
            return IOracleProvider(provider).isDisputeWindowOpen(marketId);
        }
        return block.timestamp < disputeDeadline[marketId];
    }

    /// @notice Set an internal dispute deadline for custom (non-provider-managed) markets. ADMIN.
    function setDisputeDeadline(bytes32 marketId, uint256 deadline)
        external
        onlyACRole(accessControl.ADMIN_ROLE())
    {
        disputeDeadline[marketId] = deadline;
    }

    uint256[45] private __gap;
}
