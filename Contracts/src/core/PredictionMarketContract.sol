// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {ReentrancyGuardUpgradeable} from
    "@openzeppelin/contracts-upgradeable/utils/ReentrancyGuardUpgradeable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";

import {WORNOMOUSBase} from "./WORNOMOUSBase.sol";
import {IPricingModule} from "../interfaces/IPricingModule.sol";
import {SafeExecution} from "../libraries/SafeExecution.sol";

interface IEscrowLike {
    function lock(
        bytes32 escrowId,
        address token,
        address recipient,
        uint256 amount,
        bytes32 unlockCondition,
        uint256 timeoutTimestamp
    ) external;
    function release(bytes32 escrowId) external;
    function extendDispute(bytes32 escrowId, uint256 newDeadline) external;
    function getEscrowStatus(bytes32 escrowId) external view returns (uint8);
}

interface ISettlementLike {
    function distribute(bytes32 id, address token, address[] calldata users, uint256[] calldata amounts) external;
}

interface IFeeCollectorLike {
    function getFeeSchedule(bytes32 moduleId) external view returns (uint256);
    function collectFee(bytes32 sourceModule, address token, uint256 amount) external;
}

interface IOracleAdapterLike {
    function requestResolution(bytes32 marketId, bytes calldata oracleQuery) external;
    function isDisputeWindowOpen(bytes32 marketId) external view returns (bool);
}

/// @title PredictionMarketContract
/// @notice Full prediction-market lifecycle (create → trade → resolve → payout/dispute). Most
///         complex Stage 2 contract; treated with RouterContract-level rigor.
///
/// @dev Custody model (deliberate): the LMSR market-maker reserve is a *mutable pool* held by this
///      contract. Stage 1's `EscrowContract.lock` is one-shot and only releasable in full to a
///      single recipient, so it cannot back per-trade pooled AMM payouts — instead the pool is held
///      here, `SettlementContract` performs the final pull-payment payout, and `EscrowContract` is
///      used for its Stage-1-documented Stage-2 purpose: freezing the pool during a dispute window.
///      Solvency: a market is seeded with `C(0) = b·ln(n)` at creation, so the held pool always
///      equals `C(q)`, and `C(q) >= max_i q_i` (LMSR identity) guarantees it covers the maximum
///      possible payout — the core financial invariant.
contract PredictionMarketContract is Initializable, WORNOMOUSBase, ReentrancyGuardUpgradeable {
    using SafeERC20 for IERC20;

    bytes32 public constant FEE_MODULE = keccak256("PREDICTION_MARKET");

    enum Status {
        None,
        Funding, // LPs may deposit liquidity; trading not yet open
        Open, // trading live
        Closed, // trading ended, awaiting resolution
        PendingResolution,
        Resolved,
        Disputed
    }

    struct MarketParams {
        uint8 numOutcomes;
        uint256 liquidityParam;
        uint256 fundingTime; // funding window opens (LPs deposit). 0 => open immediately
        uint256 openTime; // trading opens
        uint256 closeTime; // trading closes (was tradingDeadline)
        uint256 resolveTime; // expected resolution time (keeper triggers)
        uint256 resolutionTimeout; // dispute window length
        bytes32 collateralToken; // token address encoded as bytes32
    }

    struct Market {
        uint8 numOutcomes;
        uint256 liquidityParam;
        uint256 fundingTime;
        uint256 openTime;
        uint256 closeTime;
        uint256 resolveTime;
        uint256 resolutionTimeout;
        address collateralToken;
        address pricingModule;
        Status status;
        uint8 winningOutcome;
        uint256 pool; // collateral held = C(q)
        uint256 totalLpShares; // sum of LP liquidity contributions (1:1 collateral seeded while q=0)
    }

    IEscrowLike public escrow;
    ISettlementLike public settlement;
    IOracleAdapterLike public oracleAdapter;
    IFeeCollectorLike public feeCollector;

    mapping(bytes32 => Market) public markets;
    mapping(bytes32 => uint256[]) public quantities; // marketId => per-outcome shares
    mapping(bytes32 => mapping(uint8 => mapping(address => uint256))) public shares; // market=>outcome=>user
    mapping(bytes32 => mapping(uint8 => address[])) private _holders; // enumeration for payout
    mapping(bytes32 => mapping(uint8 => mapping(address => bool))) private _isHolder;

    mapping(bytes32 => mapping(address => uint256)) public lpShares; // market => LP => liquidity contributed
    mapping(bytes32 => address[]) private _lpHolders; // enumeration for LP residual payout
    mapping(bytes32 => mapping(address => bool)) private _isLp;

    event MarketCreated(bytes32 indexed marketId, uint8 numOutcomes, uint256 liquidityParam);
    event LiquidityAdded(bytes32 indexed marketId, address indexed provider, uint256 amount, uint256 newLiquidityParam);
    event PhaseChanged(bytes32 indexed marketId, Status status);
    event Trade(bytes32 indexed marketId, address indexed trader, uint8 outcome, bool isBuy, uint256 amount, uint256 shares);
    event MarketResolved(bytes32 indexed marketId, uint8 winningOutcome);
    event DisputeOpened(bytes32 indexed marketId);
    event DisputeClosed(bytes32 indexed marketId, uint8 finalOutcome);
    event ResolutionRequested(bytes32 indexed marketId);

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    function initialize(
        address accessControl_,
        address escrow_,
        address settlement_,
        address oracleAdapter_,
        address feeCollector_
    ) external initializer {
        __WORNOMOUSBase_init(accessControl_);
        __ReentrancyGuard_init();
        if (escrow_ == address(0) || settlement_ == address(0) || oracleAdapter_ == address(0) || feeCollector_ == address(0)) {
            revert SafeExecution.ZeroAddress();
        }
        escrow = IEscrowLike(escrow_);
        settlement = ISettlementLike(settlement_);
        oracleAdapter = IOracleAdapterLike(oracleAdapter_);
        feeCollector = IFeeCollectorLike(feeCollector_);
    }

    // ---------------------------------------------------------------------
    // Market creation
    // ---------------------------------------------------------------------
    function createMarket(bytes32 marketId, MarketParams calldata params, address pricingModule)
        external
        nonReentrant
        whenNotPausedGlobal
    {
        if (markets[marketId].status != Status.None) revert SafeExecution.Unauthorized(msg.sender);
        if (params.numOutcomes < 2) revert SafeExecution.ZeroAmount();
        if (params.liquidityParam == 0) revert SafeExecution.ZeroAmount();
        if (pricingModule.code.length == 0 || !IPricingModule(pricingModule).isPricingModule()) {
            revert SafeExecution.ZeroAddress();
        }
        // Phase timeline must be monotonic: funding <= open <= close <= resolve.
        if (params.openTime > params.closeTime || params.closeTime > params.resolveTime) {
            revert SafeExecution.DeadlineExceeded(params.closeTime, params.resolveTime);
        }

        address token = address(uint160(uint256(params.collateralToken)));
        if (token == address(0)) revert SafeExecution.ZeroAddress();

        // Initialise a zero quantity vector.
        uint256[] storage q = quantities[marketId];
        for (uint256 i; i < params.numOutcomes; ++i) {
            q.push(0);
        }

        // Seed funding = C(0): guarantees held pool == C(q) >= max payout at all times (LMSR: b*ln(n)).
        uint256[] memory zeros = new uint256[](params.numOutcomes);
        uint256 seed = IPricingModule(pricingModule).getCost(marketId, zeros, params.liquidityParam);

        // Funding window if created before openTime; otherwise trading is live immediately.
        Status status = block.timestamp < params.openTime ? Status.Funding : Status.Open;

        markets[marketId] = Market({
            numOutcomes: params.numOutcomes,
            liquidityParam: params.liquidityParam,
            fundingTime: params.fundingTime,
            openTime: params.openTime,
            closeTime: params.closeTime,
            resolveTime: params.resolveTime,
            resolutionTimeout: params.resolutionTimeout,
            collateralToken: token,
            pricingModule: pricingModule,
            status: status,
            winningOutcome: 0,
            pool: seed,
            totalLpShares: seed
        });

        // Creator's seed is their LP contribution (1:1 collateral while q=0).
        lpShares[marketId][msg.sender] = seed;
        _trackLp(marketId, msg.sender);

        IERC20(token).safeTransferFrom(msg.sender, address(this), seed);
        emit MarketCreated(marketId, params.numOutcomes, params.liquidityParam);
        emit PhaseChanged(marketId, status);
    }

    // ---------------------------------------------------------------------
    // Liquidity provision (funding phase only)
    // ---------------------------------------------------------------------
    /// @notice Deposit collateral during the funding window to deepen the market. While no shares have
    ///         been traded (q=0) the held pool equals C(0)=b·ln(n), so adding `amount` collateral scales
    ///         b linearly (new_b = b · newPool/pool) and keeps pool == C(0) — solvency preserved. LP
    ///         contribution is tracked 1:1 with collateral for the residual payout at resolution.
    function addLiquidity(bytes32 marketId, uint256 amount) external nonReentrant whenNotPausedGlobal {
        Market storage m = markets[marketId];
        _autoAdvance(m, marketId);
        if (m.status != Status.Funding) revert SafeExecution.Unauthorized(msg.sender);
        if (block.timestamp < m.fundingTime) revert SafeExecution.DeadlineExceeded(m.fundingTime, block.timestamp);
        if (amount == 0) revert SafeExecution.ZeroAmount();

        uint256 newPool = m.pool + amount;
        // Linear in b because q=0 during funding: C(0)=b·ln(n) ∝ b.
        uint256 newB = (m.liquidityParam * newPool) / m.pool;

        m.liquidityParam = newB;
        m.pool = newPool;
        lpShares[marketId][msg.sender] += amount;
        m.totalLpShares += amount;
        _trackLp(marketId, msg.sender);

        IERC20(m.collateralToken).safeTransferFrom(msg.sender, address(this), amount);
        emit LiquidityAdded(marketId, msg.sender, amount, newB);
    }

    /// @notice Permissionless phase poke: advance a market's status when its time window elapses.
    function syncPhase(bytes32 marketId) external {
        Market storage m = markets[marketId];
        Status before = m.status;
        _autoAdvance(m, marketId);
        if (m.status != before) emit PhaseChanged(marketId, m.status);
    }

    /// @dev Advance Funding->Open->Closed based on the clock. Pure state transition, no transfers.
    function _autoAdvance(Market storage m, bytes32) private {
        if (m.status == Status.Funding && block.timestamp >= m.openTime) m.status = Status.Open;
        if (m.status == Status.Open && block.timestamp >= m.closeTime) m.status = Status.Closed;
    }

    // ---------------------------------------------------------------------
    // Trading
    // ---------------------------------------------------------------------
    function buy(bytes32 marketId, uint8 outcome, uint256 amount)
        external
        nonReentrant
        whenNotPausedGlobal
        returns (uint256 sharesOut)
    {
        Market storage m = markets[marketId];
        _autoAdvance(m, marketId);
        if (m.status != Status.Open) revert SafeExecution.Unauthorized(msg.sender);
        if (block.timestamp > m.closeTime) revert SafeExecution.DeadlineExceeded(m.closeTime, block.timestamp);
        if (outcome >= m.numOutcomes) revert SafeExecution.ZeroAmount();
        if (amount == 0) revert SafeExecution.ZeroAmount();

        uint256[] memory before = quantities[marketId];
        uint256[] memory afterQ = _copyWithDelta(before, outcome, amount, true);
        int256 delta = IPricingModule(m.pricingModule).getCostOfTrade(marketId, before, afterQ, m.liquidityParam);
        uint256 cost = delta > 0 ? SafeCast.toUint256(delta) : 0;

        uint256 fee = _fee(cost);
        // Pull cost (into the pool) + fee from the trader.
        IERC20(m.collateralToken).safeTransferFrom(msg.sender, address(this), cost + fee);

        // Effects.
        quantities[marketId][outcome] = before[outcome] + amount;
        m.pool += cost;
        shares[marketId][outcome][msg.sender] += amount;
        _trackHolder(marketId, outcome, msg.sender);

        // Route fee to the FeeCollector.
        if (fee > 0) {
            _collectTradeFee(m.collateralToken, fee);
        }

        emit Trade(marketId, msg.sender, outcome, true, cost, amount);
        return amount;
    }

    function sell(bytes32 marketId, uint8 outcome, uint256 sharesIn)
        external
        nonReentrant
        whenNotPausedGlobal
        returns (uint256 amountOut)
    {
        Market storage m = markets[marketId];
        _autoAdvance(m, marketId);
        if (m.status != Status.Open) revert SafeExecution.Unauthorized(msg.sender);
        if (block.timestamp > m.closeTime) revert SafeExecution.DeadlineExceeded(m.closeTime, block.timestamp);
        if (outcome >= m.numOutcomes) revert SafeExecution.ZeroAmount();
        if (sharesIn == 0) revert SafeExecution.ZeroAmount();
        if (shares[marketId][outcome][msg.sender] < sharesIn) revert SafeExecution.InsufficientBalance(shares[marketId][outcome][msg.sender], sharesIn);

        uint256[] memory before = quantities[marketId];
        uint256[] memory afterQ = _copyWithDelta(before, outcome, sharesIn, false);
        int256 delta = IPricingModule(m.pricingModule).getCostOfTrade(marketId, before, afterQ, m.liquidityParam);
        uint256 payout = delta < 0 ? SafeCast.toUint256(-delta) : 0;

        uint256 fee = _fee(payout);
        uint256 net = payout - fee;

        // Effects.
        quantities[marketId][outcome] = before[outcome] - sharesIn;
        m.pool -= payout;
        shares[marketId][outcome][msg.sender] -= sharesIn;

        // Interactions: pay trader net, route fee.
        IERC20(m.collateralToken).safeTransfer(msg.sender, net);
        if (fee > 0) {
            _collectTradeFee(m.collateralToken, fee);
        }

        emit Trade(marketId, msg.sender, outcome, false, net, sharesIn);
        return net;
    }

    function getPrice(bytes32 marketId, uint8 outcome) external view returns (uint256) {
        Market storage m = markets[marketId];
        return IPricingModule(m.pricingModule).getPrice(marketId, outcome, quantities[marketId], m.liquidityParam);
    }

    // ---------------------------------------------------------------------
    // Resolution
    // ---------------------------------------------------------------------
    /// @notice Kick off oracle resolution after trading closes. Anyone may trigger; the oracle
    ///         adapter enforces its own trust relationship.
    function requestResolution(bytes32 marketId, bytes calldata oracleQuery) external nonReentrant {
        Market storage m = markets[marketId];
        _autoAdvance(m, marketId);
        if (m.status != Status.Open && m.status != Status.Closed) revert SafeExecution.Unauthorized(msg.sender);
        if (block.timestamp <= m.closeTime) revert SafeExecution.DeadlineExceeded(m.closeTime, block.timestamp);
        m.status = Status.PendingResolution;
        oracleAdapter.requestResolution(marketId, oracleQuery);
        emit ResolutionRequested(marketId);
    }

    /// @notice Finalize a market. Only the trusted OracleAdapterContract may call.
    function resolveMarket(bytes32 marketId, uint8 winningOutcome) external nonReentrant {
        if (msg.sender != address(oracleAdapter)) revert SafeExecution.Unauthorized(msg.sender);
        Market storage m = markets[marketId];
        if (m.status != Status.Open && m.status != Status.Closed && m.status != Status.PendingResolution) {
            revert SafeExecution.Unauthorized(msg.sender);
        }
        if (winningOutcome >= m.numOutcomes) revert SafeExecution.ZeroAmount();
        m.status = Status.Resolved;
        m.winningOutcome = winningOutcome;
        _payout(marketId, winningOutcome);
        emit MarketResolved(marketId, winningOutcome);
    }

    // ---------------------------------------------------------------------
    // Disputes (admin-arbitrated in Stage 2; decentralized resolution is a future enhancement)
    // ---------------------------------------------------------------------
    function openDispute(bytes32 marketId) external nonReentrant {
        Market storage m = markets[marketId];
        if (m.status != Status.Open && m.status != Status.Closed && m.status != Status.PendingResolution) {
            revert SafeExecution.Unauthorized(msg.sender);
        }
        if (!oracleAdapter.isDisputeWindowOpen(marketId)) revert SafeExecution.Unauthorized(msg.sender);
        m.status = Status.Disputed;

        // Freeze the pool in escrow for the dispute window, then extend it.
        uint256 base = block.timestamp + 1 days;
        IERC20(m.collateralToken).forceApprove(address(escrow), m.pool);
        escrow.lock(marketId, m.collateralToken, address(this), m.pool, keccak256("DISPUTE"), base);
        escrow.extendDispute(marketId, base + m.resolutionTimeout);
        emit DisputeOpened(marketId);
    }

    /// @dev Slither `reentrancy-no-eth` is a reviewed false positive: the function is `nonReentrant`
    ///      and the escrow release → settlement funding ordering is deliberate (funds are pulled back
    ///      before being credited for pull-payment claims).
    // slither-disable-next-line reentrancy-no-eth
    function closeDispute(bytes32 marketId, uint8 finalOutcome)
        external
        nonReentrant
        onlyACRole(accessControl.ADMIN_ROLE())
    {
        Market storage m = markets[marketId];
        if (m.status != Status.Disputed) revert SafeExecution.Unauthorized(msg.sender);
        if (finalOutcome >= m.numOutcomes) revert SafeExecution.ZeroAmount();

        // Release frozen pool back to this contract, then settle.
        if (escrow.getEscrowStatus(marketId) == 1) {
            escrow.release(marketId); // requires AUTOMATION_ROLE
        }
        m.status = Status.Resolved;
        m.winningOutcome = finalOutcome;
        _payout(marketId, finalOutcome);
        emit DisputeClosed(marketId, finalOutcome);
    }

    // ---------------------------------------------------------------------
    // Internals
    // ---------------------------------------------------------------------
    /// @dev Payout model: winners are paid $1 per winning share (LMSR guarantees pool = C(q) >= q_win,
    ///      so this is always covered); the residual pool - winnerPay is the liquidity providers' P&L,
    ///      returned to LPs pro-rata to their funding contribution. With no winning holders the entire
    ///      pool becomes LP residual (LPs recover their seed plus trader losses).
    function _payout(bytes32 marketId, uint8 winningOutcome) private {
        Market storage m = markets[marketId];
        uint256 pool = m.pool;
        if (pool == 0) return;

        address[] storage winners = _holders[marketId][winningOutcome];
        uint256 totalWinningShares = quantities[marketId][winningOutcome];
        bool hasWinners = totalWinningShares > 0 && winners.length > 0;

        address[] storage lps = _lpHolders[marketId];
        uint256 totalLp = m.totalLpShares;
        bool hasLps = lps.length > 0 && totalLp > 0;

        uint256 winnerPay = hasWinners ? totalWinningShares : 0;
        if (winnerPay > pool) winnerPay = pool; // defensive clamp; invariant guarantees pool >= q_win
        uint256 lpResidual = pool - winnerPay;

        uint256 wCount = hasWinners ? winners.length : 0;
        uint256 lCount = (lpResidual > 0 && hasLps) ? lps.length : 0;
        uint256 n = wCount + lCount;
        if (n == 0) return; // degenerate: no winners and no LPs — pool retained

        address[] memory users = new address[](n);
        uint256[] memory amounts = new uint256[](n);
        uint256 idx;

        if (wCount > 0) {
            uint256 acc;
            for (uint256 i; i < winners.length; ++i) {
                users[idx] = winners[i];
                uint256 amt = (i == winners.length - 1)
                    ? winnerPay - acc // last winner absorbs rounding dust
                    : shares[marketId][winningOutcome][winners[i]];
                acc += amt;
                amounts[idx] = amt;
                idx++;
            }
        }

        if (lCount > 0) {
            uint256 acc;
            for (uint256 i; i < lps.length; ++i) {
                users[idx] = lps[i];
                uint256 amt = (i == lps.length - 1)
                    ? lpResidual - acc // last LP absorbs rounding dust
                    : (lpResidual * lpShares[marketId][lps[i]]) / totalLp;
                acc += amt;
                amounts[idx] = amt;
                idx++;
            }
        }

        m.pool = 0;
        // Fund the settlement contract, then credit pull-payment balances.
        IERC20(m.collateralToken).safeTransfer(address(settlement), pool);
        settlement.distribute(marketId, m.collateralToken, users, amounts);
    }

    function _collectTradeFee(address token, uint256 fee) private {
        IERC20(token).forceApprove(address(feeCollector), fee);
        feeCollector.collectFee(FEE_MODULE, token, fee);
    }

    function _fee(uint256 base) private view returns (uint256) {
        uint256 bps = feeCollector.getFeeSchedule(FEE_MODULE);
        return (base * bps) / 10_000;
    }

    function _copyWithDelta(uint256[] memory arr, uint8 idx, uint256 delta, bool add)
        private
        pure
        returns (uint256[] memory out)
    {
        out = new uint256[](arr.length);
        for (uint256 i; i < arr.length; ++i) {
            out[i] = arr[i];
        }
        out[idx] = add ? out[idx] + delta : out[idx] - delta;
    }

    function _trackHolder(bytes32 marketId, uint8 outcome, address user) private {
        if (!_isHolder[marketId][outcome][user]) {
            _isHolder[marketId][outcome][user] = true;
            _holders[marketId][outcome].push(user);
        }
    }

    function _trackLp(bytes32 marketId, address user) private {
        if (!_isLp[marketId][user]) {
            _isLp[marketId][user] = true;
            _lpHolders[marketId].push(user);
        }
    }

    function getQuantities(bytes32 marketId) external view returns (uint256[] memory) {
        return quantities[marketId];
    }

    function getMarketStatus(bytes32 marketId) external view returns (uint8) {
        return uint8(markets[marketId].status);
    }

    uint256[39] private __gap; // reduced by 3 for lpShares/_lpHolders/_isLp
}
