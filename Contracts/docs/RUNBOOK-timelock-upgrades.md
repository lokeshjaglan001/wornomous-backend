# WORNOMOUS — Timelock, Upgrade & Admin Runbook

Operational procedures for privileged actions on the WORNOMOUS protocol: UUPS upgrades, timelocked
admin actions, emergency pause, and the role/trust surface an auditor and the ops multisig must
understand.

---

## 1. Roles & who holds them

Authorization is centralized in `AccessControlContract` (the ACL). Every other contract queries it.

| Role | Constant | Purpose | Held by (post-deploy) |
|------|----------|---------|-----------------------|
| `DEFAULT_ADMIN_ROLE` | `0x00` | OpenZeppelin role admin (grant/revoke roles) | **Admin multisig** |
| `ADMIN_ROLE` | `keccak256("ADMIN_ROLE")` | Config, pause, timelock proposals, upgrade authorization | **Admin multisig**, the **ACL itself** (for timelocked self-calls) |
| `DISPUTE_ROLE` | `keccak256("DISPUTE_ROLE")` | **Only** `Escrow.extendDispute` | PredictionMarket (dispute module) |
| `EXECUTOR_ROLE` | `keccak256("EXECUTOR_ROLE")` | `Settlement.distribute` | PredictionMarket, Options |
| `AUTOMATION_ROLE` | `keccak256("AUTOMATION_ROLE")` | `Escrow.release`, `Perp.liquidate` | PredictionMarket, LiquidationKeeper, Options |
| `AI_AGENT_ROLE` | `keccak256("AI_AGENT_ROLE")` | Spending-cap-gated agent actions | Session-key agents (per account) |

`DeployFullSystem` deploys with the ephemeral deployer holding `ADMIN`/`DEFAULT_ADMIN`, wires all
cross-contract roles, hands `ADMIN_ROLE` + `DEFAULT_ADMIN_ROLE` to the configured admin EOA, then
**renounces the deployer's roles**. The admin EOA MUST be replaced by / already be a multisig — see §6.

---

## 2. Timelock

- Delay: **`TIMELOCK_DELAY = 2 days`** (constant in `AccessControlContract`).
- Two-phase: `proposeAdminAction(actionId, data)` → wait ≥ 2 days → `executeAfterTimelock(actionId)`.
- Both phases require `ADMIN_ROLE`.
- `data` non-empty → low-level called against the ACL on execute. `data` empty → the action is a
  **gating flag only** (used to authorize a UUPS upgrade, see §3).
- `isActionExecuted(actionId)` returns whether an action's timelock has been satisfied and executed.

`actionId` is caller-chosen but by convention derived from the action's parameters so it is unique and
reproducible (see the upgrade formula in §3).

---

## 3. UUPS upgrade procedure

Every upgradeable contract (`WORNOMOUSBase`-derived, and the ACL itself) gates `_authorizeUpgrade` on:

```
require ADMIN_ROLE(msg.sender)
require accessControl.isActionExecuted( keccak256(abi.encode("UPGRADE", <proxy>, <newImpl>)) )
```

So an upgrade is a timelocked action keyed to the exact `(proxy, newImplementation)` pair. Steps:

1. **Deploy** the new implementation contract. Record its address `NEW_IMPL`.
2. **Compute the action id** for the proxy being upgraded:
   ```
   ACTION_ID = keccak256(abi.encode("UPGRADE", PROXY_ADDR, NEW_IMPL))
   # cast:
   cast keccak $(cast abi-encode "f(string,address,address)" "UPGRADE" $PROXY_ADDR $NEW_IMPL)
   ```
3. **Propose** (T+0), empty data — this is a gating action:
   ```
   acl.proposeAdminAction(ACTION_ID, "0x")
   ```
4. **Wait ≥ 2 days.**
5. **Execute the timelock** (marks the gate satisfied):
   ```
   acl.executeAfterTimelock(ACTION_ID)
   ```
6. **Upgrade the proxy** (now `_authorizeUpgrade` passes):
   ```
   IProxy(PROXY_ADDR).upgradeToAndCall(NEW_IMPL, initCalldataOrEmpty)
   ```

Notes:
- The gate is single-use per `(proxy, newImpl)`. A different implementation address requires a new
  proposal + wait.
- Re-proposing the same `actionId` before execution is rejected while one is pending.
- Upgrading the **ACL itself** follows the identical flow (its own `_authorizeUpgrade` reads its own
  `executedActions`).

---

## 4. Non-upgrade admin actions (config changes via timelock)

For sensitive config you want time-delayed, route it through the timelock with non-empty `data`:

1. `acl.proposeAdminAction(ACTION_ID, encodedCall)` where `encodedCall` is the ABI-encoded call to
   execute against the ACL after the delay.
2. Wait ≥ 2 days.
3. `acl.executeAfterTimelock(ACTION_ID)` — performs `address(this).call(data)`.

Direct ADMIN config setters (fee schedules, per-asset feeds, oracle sources, max leverage, etc.) are
**not** timelocked — they are immediate ADMIN calls. Timelock is for upgrades and any action the ops
policy decides to delay.

---

## 5. Trust surface — PredictionMarket dispute role (narrowed)

`PredictionMarketContract` is the dispute module and must call `EscrowContract.extendDispute`. It holds
the **narrow `DISPUTE_ROLE`**, which gates **only** `extendDispute` — **not** `ADMIN_ROLE`. So the PM
**cannot** reach `proposeAdminAction`, `executeAfterTimelock`, `pauseGlobal`, role grants, or upgrade
authorization. A bug in PM is contained to extending dispute windows; it is **not** an admin compromise.

**Notes for audit / ops:**
- `extendDispute` only pushes an escrow's timeout later (never releases/refunds funds); worst case from
  a PM bug is a dispute window extended beyond intent. Bound and low-severity by design.
- A PM upgrade is still a normal timelocked UUPS upgrade (§3), but it is no longer admin-critical.
- If additional privileged escrow ops are added later, gate them behind `DISPUTE_ROLE` too — never widen
  the PM back to `ADMIN_ROLE`.

---

## 6. Admin key custody

- Post-deploy, `ADMIN_ROLE` + `DEFAULT_ADMIN_ROLE` must be held by a **multisig** (e.g. a Gnosis Safe,
  ≥ 3-of-5 for mainnet), never a single EOA.
- The 2-day timelock on upgrades gives the community/monitoring a window to react to a malicious or
  mistaken upgrade proposal. Monitor `TimelockProposed` events (see §7).
- Grant/revoke of roles (`DEFAULT_ADMIN_ROLE` actions) is **not** timelocked — protect it with the
  multisig threshold and off-chain change control.

---

## 7. Emergency pause (immediate, no timelock)

- `acl.pauseGlobal()` / `acl.unpauseGlobal()` — `ADMIN_ROLE`, takes effect immediately. Every
  `whenNotPausedGlobal` entrypoint across all stages reverts while paused.
- Use for active incidents. It does not stop in-flight async settlements (e.g. a GMX order already
  submitted will still be executed by the venue keeper); it blocks new user actions.

---

## 8. Monitoring checklist

Alert on these ACL events:
- `TimelockProposed(actionId, executeAfter)` — a privileged action (possibly an upgrade) was queued.
  Cross-check `actionId` against expected `(proxy, newImpl)` upgrades; an unexpected id is an incident.
- `TimelockExecuted(actionId)` — an action's delay elapsed and it fired.
- `GlobalPaused` / `GlobalUnpaused`.
- Any `RoleGranted` / `RoleRevoked` for `ADMIN_ROLE` or `DEFAULT_ADMIN_ROLE`.
