# WORNOMOUS — Contract Interface Map

Backend authority for every on-chain call/decode. Extracted from compiled ABIs in
`Contracts/out/*` (authoritative — matches deployed bytecode), enriched with roles/callgraph
from `Contracts/src`. **Never call a function or decode an event with a signature not in this
file.** Regenerate ABI portion with `Contracts` → `node /tmp/abimap.mjs` (script in repo history)
or `forge inspect <C> abi`.

Solc 0.8.24, UUPS proxies, `via_ir`. All upgradeable core contracts extend `WORNOMOUSBase`
(holds `accessControl`, `GloballyPaused` guard, UUPS `_authorizeUpgrade` behind ADMIN + timelock).

---

## Roles (`AccessControlContract`)

`keccak256` constants. Backend needs these to know who may call what and to grant test roles.

| Role | keccak256("...") | Grants |
|---|---|---|
| `DEFAULT_ADMIN_ROLE` | `0x00` | role admin |
| `ADMIN_ROLE` | `"ADMIN_ROLE"` | config setters, pause, timelock, upgrades |
| `EXECUTOR_ROLE` | `"EXECUTOR_ROLE"` | Vault.rebalance, Settlement.distribute |
| `AI_AGENT_ROLE` | `"AI_AGENT_ROLE"` | swap w/ spending-cap enforcement |
| `AUTOMATION_ROLE` | `"AUTOMATION_ROLE"` | Escrow.release, Treasury.executePolicy, keeper liquidation |
| `DISPUTE_ROLE` | `"DISPUTE_ROLE"` | dispute module (Stage 2) |

Global pause: `AccessControlContract.pauseGlobal()/unpauseGlobal()`; every core contract reverts
`GloballyPaused()` when set. Backend must surface this as a distinct error, not a generic revert.

Spending cap: `checkSpendingCap(agent, amount)` is **state-changing** (records spend, rolling
window). `spendingCaps(addr) -> (cap, period, windowStart, spentInWindow)`.

---

## Deploy order + addresses

Deploy via `Contracts/script/DeployFullSystem.s.sol` (reuses `test/util/WORNOMOUSFullDeployer.sol :
WORNOMOUSFullStack.deployFullSystem(admin, entryPoint)`). Backend integration/e2e reuse this — do
**not** reimplement deployment. Needs ERC-4337 EntryPoint **v0.6** at
`0x5FF137D4b0FDCD49DcA30c7CF57E578a026d2789` (env `ENTRY_POINT`) — must be `vm.etch`/deployed on
Anvil. `run()` logs all 16 addresses to stdout; parse or read `broadcast/*.json`.

Order (dependency-driven): AccessControl → Registry → Router → Escrow → Settlement → Treasury →
FeeCollector → LMSRPricingModule → OracleAdapter → PredictionMarket → Rewards → WalletFactory →
Perpetual → Options → Identity → LiquidationKeeper. **VaultContracts are per-asset, deployed
separately.** Adapters (Uniswap/Aave/Lido/Bridge/GMXPerp/Restaking + oracle providers) are
non-upgradeable, registered into `Registry` by `protocolId` after core is up.

---

## Core contracts (backend-relevant surface)

### AccessControlContract
- `initialize(address admin)`
- setters (ADMIN): `setSpendingCap(agent,cap,periodSeconds)`, `setSelectorRole(bytes4,role)`, `grantRole/revokeRole`
- `checkSpendingCap(agent,amount) -> bool` **(state-changing)**
- views: `hasRole(role,acct)`, `isAuthorized(caller,selector)`, `paused()`, `isActionExecuted(id)`, `spendingCaps(addr)->(cap,period,windowStart,spent)`, `selectorRole(bytes4)`
- timelock: `proposeAdminAction(id,data)` → wait `TIMELOCK_DELAY` (2 days) → `executeAfterTimelock(id)`
- pause: `pauseGlobal()`,`unpauseGlobal()`
- session: `validateSessionKey(sig,msgHash,expectedSigner) -> bool` [pure]
- **Events:** `SpendingCapSet(agent,cap,period)`, `GlobalPaused(by)`, `GlobalUnpaused(by)`, `TimelockProposed(id,executeAfter)`, `TimelockExecuted(id)`, `SelectorRoleSet(sel,role)`, OZ `RoleGranted/RoleRevoked/RoleAdminChanged`

### Registry
- `registerAdapter(protocolId,adapter,version)` / `deprecateAdapter(protocolId)` — auth via `isAuthorized(sender, selector)`
- views: `getAdapter(protocolId)->address` (reverts if inactive), `isApprovedAdapter(addr)->bool`, `listActiveAdapters()->bytes32[]`, `adapters(id)->(addr,version,active)`
- **Events:** `AdapterRegistered(protocolId,adapter,version)`, `AdapterDeprecated(protocolId)`

### RouterContract — execution entry point
- `executeSwap(SwapParams) -> amountOut` — `SwapParams{ bytes32 protocolId; address tokenIn; address tokenOut; uint256 amountIn; uint256 minAmountOut; uint256 deadline; bytes adapterCalldata }`
- `executeBridge(BridgeParams) -> bytes32 executionId` — `BridgeParams{ bytes32 protocolId; address token; uint256 amount; uint256 dstChainId?; address recipient; uint256 deadline; bytes adapterCalldata }` (tuple: `(bytes32,address,uint256,uint256,address,uint256,bytes)`)
- `executeMultiStep(Step[]) -> bytes32` — `Step{ bytes32 protocolId; bytes callData }`
- `retryFailedExecution(bytes32 executionId)` — once only
- `simulateExecution(bytes callData) -> (bool success, uint256 estimatedOut)` [view]
- `forwardAndExecute(adapter,token,amount,data) -> uint256` (internal helper path, exposed)
- `setSlippageBound(maxBps)` (ADMIN); views `maxSlippageBps()`, `failedExecutions(id)->(user,protocolId,tokenIn,amountIn,calldata,failed,retried)`
- **Events (INDEX THESE):** `ExecutionStarted(id idx, user idx, protocolId)`, `ExecutionCompleted(id idx, amountOut)`, `ExecutionFailed(id idx, string reason)`, `ExecutionRetried(id idx)`, `SlippageBoundSet(bps)`
- **Reverts:** `DeadlineExceeded(deadline,now)`, `SlippageExceeded(minOut,actual)`, `Unauthorized(caller)`, `GloballyPaused()`, `ZeroAmount/ZeroAddress`

### VaultContract (ERC-4626, per-asset)
- `initialize(accessControl, asset, name, symbol)`
- standard 4626: `deposit/mint/withdraw/redeem`, `convertToShares/Assets`, `totalAssets`, `previewX`
- `rebalance(bytes strategyData)` (EXECUTOR); `setRebalanceTolerance(bps)`,`setRegistry(addr)`,`pause()/unpause()` (ADMIN)
- **Events:** ERC4626 `Deposit(sender idx, owner idx, assets, shares)`, `Withdraw(sender idx,receiver idx,owner idx,assets,shares)`, `Rebalanced(executor idx, protocolId, assetsBefore, assetsAfter)`, ERC20 `Transfer/Approval`

### EscrowContract
- `lock(bytes32 escrowId, address token, address recipient, uint256 amount, bytes32 unlockCondition, uint256 timeoutTimestamp)` ⚠ **has `recipient` param (stage prompt omitted it)**
- `release(escrowId)` (AUTOMATION), `refund(escrowId)` (after timeout), `extendDispute(escrowId,newDeadline)` (ADMIN/DISPUTE)
- views: `getEscrowStatus(id)->uint8` {0=Locked,1=Released,2=Refunded}, `escrows(id)->(depositor,token,recipient,amount,unlockCondition,timeout,status)`
- **Events:** `Locked(id idx, depositor idx, token, amount)`, `Released(id idx, recipient idx)`, `Refunded(id idx, depositor idx)`, `DisputeExtended(id idx, newDeadline)`

### SettlementContract (pull-payment)
- `distribute(bytes32 id, address token, address[] users, uint256[] amounts)` (EXECUTOR) ⚠ **has `token` param (stage prompt omitted it)**
- `claim(bytes32 id) -> amount`, `computePayout(id,users,amounts) -> (addr[],uint[])` [view]
- views: `getClaimable(user,id)->uint`, `claimable(user,id)`, `payoutToken(id)`
- **Events:** `Distributed(id idx, bytes32 batchHash)`, `Claimed(user idx, id idx, amount)`, `PayoutComputed(id idx)`

### TreasuryContract
- `scheduleWithdrawal(address token, address to, uint256 amount, uint256 unlockTime) -> bytes32` ⚠ **`token` first arg**
- `confirmWithdrawal(id)`,`executeWithdrawal(id)`,`cancelWithdrawal(id)` (ADMIN); `depositERC20(token,amount)`,`deposit()[payable]`
- `setPolicy(id,(perX,cap,active))`,`executePolicy(id)` (AUTOMATION)
- views: `withdrawals(id)->(token,to,amount,unlockTime,confirmCount,confirmed,cancelled,executed)`, `confirmations(id,addr)`, `multiSigThresholdAmount()`, `requiredConfirmations()`
- **Events:** `WithdrawalScheduled/Confirmed/Executed/Cancelled`, `Deposited(from idx,token,amount)`, `PolicySet/PolicyExecuted`

### FeeCollector
- `collectFee(bytes32 sourceModule, address token, uint256 amount)` (authorized collectors/adapters)
- `setFeeSchedule(moduleId,bps)` (ADMIN, ≤ `MAX_FEE_BPS`=1000), `getFeeSchedule(moduleId)->bps`
- `distributeFees(token,recipients[],sharesBps[])` (ADMIN, Σ=10000), `withdrawAccumulatedFees(token,to)` (treasury only), `setAuthorizedCollector(addr,bool)`
- views: `accumulatedFees(token)`, `authorizedCollectors(addr)`
- **Events:** `FeeCollected(sourceModule idx, token idx, amount)`, `FeesDistributed(token idx, total)`, `FeeScheduleUpdated(moduleId idx, bps)`, `CollectorAuthorized(addr idx,bool)`

---

## Prediction / Stage 2

### PredictionMarketContract
- `createMarket(bytes32 marketId, MarketParams, address pricingModule)` — `MarketParams{ uint8 numOutcomes; uint256 liquidityParam; uint256 tradingDeadline; uint256 resolutionTimeout; bytes32 collateralToken }`
- `buy(marketId,outcome,amount)->shares`, `sell(marketId,outcome,sharesIn)->amount`
- `resolveMarket(marketId,winningOutcome)` (only OracleAdapter), `requestResolution(marketId,query)`, `openDispute(id)`, `closeDispute(id,finalOutcome)` (ADMIN)
- views: `getPrice(id,outcome)`, `getQuantities(id)->uint[]`, `getMarketStatus(id)->uint8`, `markets(id)->(numOutcomes,liq,tradingDeadline,resTimeout,pricingModule,collateralToken?,status,winningOutcome,pool)`, `shares(id,outcome,user)`, `FEE_MODULE()` = keccak256("PREDICTION_MARKET")
- **Events:** `MarketCreated(id idx,numOutcomes,liq)`, `Trade(id idx, trader idx, outcome, isBuy, amount, shares)`, `MarketResolved(id idx, winningOutcome)`, `DisputeOpened(id idx)`, `DisputeClosed(id idx, finalOutcome)`, `ResolutionRequested(id idx)`

### OracleAdapterContract
- `setOracleSource(marketId,provider)` (ADMIN), `setPredictionMarket(pm)`, `setDisputeDeadline(marketId,deadline)`
- `requestResolution(marketId,query)` (only PM), `receiveResult(marketId,result)` (only registered provider) → calls `PM.resolveMarket`
- views: `isDisputeWindowOpen(id)->bool`, `oracleSource(id)`, `resolutionRequested(id)`, `disputeDeadline(id)`
- **Events:** `OracleSourceSet(id idx, provider idx)`, `ResolutionRequested(id idx, query)`, `ResultReceived(id idx, winningOutcome)`, `PredictionMarketSet(pm idx)`

### RewardsContract
- `accrueRewards(user,marketId,amount)` (only PM), `claimRewards(user)->total` (paginated, `MAX_MARKETS_PER_CLAIM`, `claimCursor(user)`)
- `setRewardRate(marketId,rate)`,`setRewardToken(addr)`,`setPredictionMarket(pm)` (ADMIN)
- views: `getClaimable(user,marketId)`, `getUserMarketCount(user)`, `rewards(user,marketId)`, `userMarkets(user,i)`
- **Events:** `RewardsAccrued(user idx, marketId idx, amount)`, `RewardsClaimed(user idx, total)`, `RewardRateSet(marketId idx, rate)`

### LMSRPricingModule (pure, IPricingModule)
- `getPrice(id,outcome,quantities[],liq)->uint` [pure], `getCost(id,quantities[],liq)`, `getCostOfTrade(id,before[],after[],liq)->int`
- reverts `InvalidLiquidity()`, `TooFewOutcomes()`, PRBMath overflow errors

### WalletFactory / SmartAccountContract (ERC-4337 v0.6)
- `WalletFactory.createAccount(owner,salt)->account` (idempotent CREATE2), `getAddress(owner,salt)->address` [view]; event `AccountCreated(owner idx, account idx, salt)`
- `SmartAccount`: `validateUserOp(userOp,hash,missingFunds)->uint`, `execute(target,value,data)`, `registerSessionKey(sessionKey,validUntil,allowedSelectors[],spendWords[])`, `revokeSessionKey(sk)`; views `isSessionKeyAllowed(sk,sel)`, `owner()`, `entryPoint()`
- **Events:** `Executed(target idx,value)`, `SessionKeyRegistered(sk idx,validUntil)`, `SessionKeyRevoked(sk idx)`
- reverts: `SelectorNotAllowed(sk,sel)`, `SessionKeyExpired(sk)`, `SpendingCapExceeded(sk,amount)`, `NotOwnerOrEntryPoint()`

---

## Derivatives / Identity / Keeper (Stage 3)

### PerpetualContract (wraps GMX-style venue)
- `openPosition(order,leverage)->positionId [payable]` — order tuple `(address market,address collateralToken,uint256 sizeUsd,uint8 direction,uint256 acceptablePrice,uint256 executionFee,uint256 collateralAmount)`; async — real position on `PositionOpened(reqId, positionKey)` callback
- `closePosition(positionId, order) [payable]`, `liquidate(positionId)` (AUTOMATION, re-checks venue health)
- views: `isPositionLiquidatable(id)`, `getFundingRate(market)`, `maxLeverage()`, `positions(id)->(owner,market,collateralToken,direction,size,leverage,positionKey,status)`
- **Events:** `PositionRequested(reqId idx, owner idx, positionKey)`, `PositionOpened(reqId idx, positionKey)`, `PositionCloseRequested/Closed/Cancelled/CloseReverted`, `PositionLiquidated(id idx, liquidator idx, positionKey)`
- ⚠ async two-phase (request→callback). Indexer must correlate `orderToPosition(orderKey)`.

### OptionsContract
- `writeOption(OptionParams)->optionId` — `OptionParams{ address underlying; uint256 strike; uint256 expiry; uint8 optionType(0=call,1=put); uint256 collateralAmount }`
- `exercise(optionId)`, `expire(optionId)`; view `getOption(id)->(writer,holder,underlying,strike,expiry,optionType,collateral,status)`
- **Events:** `OptionWritten(id idx, writer idx, underlying, strike, expiry, optionType)`, `OptionExercised(id idx, holder idx, payout)`, `OptionExpired(id idx)`

### IdentityContract
- `registerVerifier(credType,verifier)` (ADMIN), `attestCredential(user,credType,proof)` (only verifier), `revokeCredential(user,credType)`
- views: `getReputationScore(user)`, `hasCredential(user,credType)`, `activeCredentialCount(user)`, `firstAttestedAt(user)`, `attestedAt(user,credType)`
- **Events:** `VerifierRegistered(credType idx, verifier idx)`, `CredentialAttested(user idx, credType idx)`, `CredentialRevoked(user idx, credType idx)`

### LiquidationKeeperContract
- `checkLiquidatable(positionId,positionType)->bool` [view] — `positionType` ∈ {`LENDING()`,`PERP()`,`VAULT()`}
- `executeLiquidation(positionId,positionType)->keeperReward` (re-verifies, pays bounty)
- `setKeeperConfig(rewardToken,bounty)` (ADMIN)
- **Events:** `LiquidationChecked(positionId idx, bool)`, `LiquidationExecuted(positionId idx, keeper idx, reward)`

---

## Adapters (`IProtocolAdapter`)

All: `getQuote(bytes)->uint [view]`, `buildTx(bytes)->(target,callData) [view]`, `executeAdapter(bytes)->amountOut`, `getPositions(user)->bytes`, `getRiskScore()->uint`.
Concrete: `UniswapAdapter` (V3 SwapRouter), `AaveAdapter` (V3 Pool, action-typed), `LidoAdapter` (stETH), `BridgeAdapter` (Circle CCTP, USDC), `GMXPerpAdapter` (perp orders + callbacks), `RestakingAdapter` (EigenLayer; `restake(operator,amount)`, `unstake(amount,unbonding)`, `getOperatorRisk(op)`, `setApprovedOperator(op,bool)` ADMIN, event `Restaked/UnstakeInitiated/OperatorApproved`).
Oracle providers (`IOracleProvider`): `UMAOracleProvider` (assert/dispute/settle), `ChainlinkOracleProvider` (arm/resolve). `ChainlinkPriceFeed`: `getPrice(underlying)->uint`, `setFeed(underlying,feed)` (ADMIN).

`executeAdapter` params are ABI-encoded per adapter — decode/encode blobs backend-side must match
each adapter's `_decode`. Backend builds these via the typed clients in `common/contracts`.

---

## Divergences from stage prompts (code wins — verified against ABI)

1. `SettlementContract.distribute` takes **`address token`** as 2nd arg — payout token is explicit, not inferred.
2. `TreasuryContract.scheduleWithdrawal` takes **`address token`** as 1st arg.
3. `EscrowContract.lock` takes **`address recipient`** — recipient fixed at lock time (release has no recipient arg).
4. `AccessControlContract` has a **5th role `DISPUTE_ROLE`** beyond the 4 in the prompt.
5. `RouterContract` exposes **`forwardAndExecute`** (adapter-forwarding helper) not in prompt.
6. `PerpetualContract` open/close are **async payable two-phase** (request → GMX callback), not synchronous.
7. `SmartAccountContract.registerSessionKey` takes **`uint256[] spendWords`** (per-selector spend rules) beyond selectors.
8. Fee module id for prediction = `PredictionMarketContract.FEE_MODULE()` (read on-chain, don't hardcode).

Backend must model these exactly. Every typed client in `common/contracts` is built from this file.
