// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {ReentrancyGuardUpgradeable} from
    "@openzeppelin/contracts-upgradeable/utils/ReentrancyGuardUpgradeable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {WORNOMOUSBase} from "./WORNOMOUSBase.sol";
import {SafeExecution} from "../libraries/SafeExecution.sol";

/// @title RewardsContract
/// @notice LP/maker reward accrual + claiming for prediction-market liquidity providers. Uses the
///         same pull-payment pattern as Stage 1's SettlementContract. Claims are paginated over a
///         per-user market list to avoid an unbounded-iteration gas DoS.
contract RewardsContract is Initializable, WORNOMOUSBase, ReentrancyGuardUpgradeable {
    using SafeERC20 for IERC20;

    uint256 public constant MAX_MARKETS_PER_CLAIM = 50;

    address public predictionMarket; // only allowlisted accruer
    address public rewardToken;

    mapping(address => mapping(bytes32 => uint256)) public rewards; // user => market => amount
    mapping(bytes32 => uint256) public rewardRate; // per-market rate (read by PM off-accrual)
    mapping(address => bytes32[]) public userMarkets; // user => markets they've accrued in
    mapping(address => mapping(bytes32 => bool)) private _seenMarket;
    mapping(address => uint256) public claimCursor; // pagination position per user

    event RewardsAccrued(address indexed user, bytes32 indexed marketId, uint256 amount);
    event RewardsClaimed(address indexed user, uint256 totalAmount);
    event RewardRateSet(bytes32 indexed marketId, uint256 rate);
    event PredictionMarketSet(address indexed predictionMarket);

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    function initialize(address accessControl_) external initializer {
        __WORNOMOUSBase_init(accessControl_);
        __ReentrancyGuard_init();
    }

    function setPredictionMarket(address pm) external onlyACRole(accessControl.ADMIN_ROLE()) {
        if (pm == address(0)) revert SafeExecution.ZeroAddress();
        predictionMarket = pm;
        emit PredictionMarketSet(pm);
    }

    function setRewardToken(address token) external onlyACRole(accessControl.ADMIN_ROLE()) {
        if (token == address(0)) revert SafeExecution.ZeroAddress();
        rewardToken = token;
    }

    function setRewardRate(bytes32 marketId, uint256 rate) external onlyACRole(accessControl.ADMIN_ROLE()) {
        rewardRate[marketId] = rate;
        emit RewardRateSet(marketId, rate);
    }

    /// @notice Credit `amount` to `user` for `marketId`. Only the allowlisted PredictionMarket.
    function accrueRewards(address user, bytes32 marketId, uint256 amount) external {
        if (msg.sender != predictionMarket) revert SafeExecution.Unauthorized(msg.sender);
        if (amount == 0) revert SafeExecution.ZeroAmount();
        if (!_seenMarket[user][marketId]) {
            _seenMarket[user][marketId] = true;
            userMarkets[user].push(marketId);
        }
        rewards[user][marketId] += amount;
        emit RewardsAccrued(user, marketId, amount);
    }

    /// @notice Claim accrued rewards across up to MAX_MARKETS_PER_CLAIM markets per call (paginated
    ///         via a per-user cursor). Zeroes each entry before transferring (checks-effects-interactions).
    function claimRewards(address user) external nonReentrant returns (uint256 totalClaimed) {
        bytes32[] storage mkts = userMarkets[user];
        uint256 len = mkts.length;
        if (len == 0) revert SafeExecution.ZeroAmount();

        uint256 start = claimCursor[user];
        if (start >= len) start = 0; // wrap
        uint256 end = start + MAX_MARKETS_PER_CLAIM;
        if (end > len) end = len;

        for (uint256 i = start; i < end; ++i) {
            bytes32 mid = mkts[i];
            uint256 amt = rewards[user][mid];
            if (amt > 0) {
                rewards[user][mid] = 0; // effect before interaction
                totalClaimed += amt;
            }
        }

        // Advance cursor; wrap to 0 once the end is reached so later accruals can be re-scanned.
        claimCursor[user] = end >= len ? 0 : end;

        if (totalClaimed == 0) revert SafeExecution.ZeroAmount();
        IERC20(rewardToken).safeTransfer(user, totalClaimed);
        emit RewardsClaimed(user, totalClaimed);
    }

    function getClaimable(address user, bytes32 marketId) external view returns (uint256) {
        return rewards[user][marketId];
    }

    function getUserMarketCount(address user) external view returns (uint256) {
        return userMarkets[user].length;
    }

    uint256[43] private __gap;
}
