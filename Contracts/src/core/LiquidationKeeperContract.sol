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

interface IPerpetualLike {
    function isPositionLiquidatable(bytes32 positionId) external view returns (bool);
    function liquidate(bytes32 positionId) external;
}

/// @title LiquidationKeeperContract
/// @notice Thin routing + incentive layer for liquidations. It NEVER computes eligibility itself —
///         that lives in each venue/contract (e.g. PerpetualContract re-verifies on its venue). This
///         contract routes by `positionType`, re-verifies (defense in depth), forwards the real
///         liquidation call, and pays the keeper a bounty.
/// @dev Reward model: a keeper-incentive POOL (this contract's `rewardToken` balance), toppable by
///      anyone / TreasuryContract. Chosen over per-position penalty seizure because the thin wrapper
///      holds no position collateral to seize; the pool keeps third-party bots economically viable.
contract LiquidationKeeperContract is Initializable, WORNOMOUSBase, ReentrancyGuardUpgradeable {
    using SafeERC20 for IERC20;

    bytes32 public constant PERP = keccak256("PERP");
    bytes32 public constant LENDING = keccak256("LENDING");
    bytes32 public constant VAULT = keccak256("VAULT");

    IRegistry public registry;
    address public perpetualContract;
    address public rewardToken;
    uint256 public keeperBounty; // flat bounty per successful liquidation, from the pool

    event LiquidationChecked(bytes32 indexed positionId, bool liquidatable);
    event LiquidationExecuted(bytes32 indexed positionId, address indexed keeper, uint256 keeperReward);
    event KeeperConfigSet(address rewardToken, uint256 bounty);

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    function initialize(address accessControl_, address registry_, address perpetualContract_) external initializer {
        __WORNOMOUSBase_init(accessControl_);
        __ReentrancyGuard_init();
        if (registry_ == address(0) || perpetualContract_ == address(0)) revert SafeExecution.ZeroAddress();
        registry = IRegistry(registry_);
        perpetualContract = perpetualContract_;
    }

    function setKeeperConfig(address rewardToken_, uint256 bounty) external onlyACRole(accessControl.ADMIN_ROLE()) {
        rewardToken = rewardToken_;
        keeperBounty = bounty;
        emit KeeperConfigSet(rewardToken_, bounty);
    }

    /// @notice Route the eligibility check to the correct venue. Never computes eligibility itself.
    function checkLiquidatable(bytes32 positionId, bytes32 positionType) public view returns (bool) {
        if (positionType == PERP) {
            return IPerpetualLike(perpetualContract).isPositionLiquidatable(positionId);
        }
        // LENDING / VAULT venue health-checks route here once those adapters expose a check; not
        // wired in Stage 3 (Aave health is read off-chain by the Risk Engine today).
        revert SafeExecution.ZeroAddress();
    }

    function executeLiquidation(bytes32 positionId, bytes32 positionType)
        external
        nonReentrant
        whenNotPausedGlobal
        returns (uint256 keeperReward)
    {
        // Defense in depth: re-verify even though the venue re-checks again inside its liquidate().
        // checkLiquidatable reverts for any unsupported positionType, so past this point it is PERP.
        bool ok = checkLiquidatable(positionId, positionType);
        emit LiquidationChecked(positionId, ok);
        if (!ok) revert SafeExecution.Unauthorized(msg.sender);

        IPerpetualLike(perpetualContract).liquidate(positionId);

        // Pay the keeper bounty from the incentive pool (bounded by available balance).
        keeperReward = keeperBounty;
        if (keeperReward > 0 && rewardToken != address(0)) {
            uint256 bal = IERC20(rewardToken).balanceOf(address(this));
            if (keeperReward > bal) keeperReward = bal;
            if (keeperReward > 0) IERC20(rewardToken).safeTransfer(msg.sender, keeperReward);
        }
        emit LiquidationExecuted(positionId, msg.sender, keeperReward);
    }

    uint256[45] private __gap;
}
