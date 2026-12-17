# Contract API, Roles, and Configuration

Swap and compound `bytes` arguments use the [version-2 envelope](new-features.md#swap-execution-data) with a quoted input cap. The four Core function signatures and all deposit encodings are unchanged.

This guide covers project-contract administration and public integration parameters. User journeys are in [existing features](existing-features.md) and [new features](new-features.md). It does not document the Commission Vault's internal governance or payout rules.

## Roles and permissions

Four project contracts have separate owners: METRO, xMETRO, ThorMigrationEscrow, and RewardDistributor. The Adapter has **no independent owner**: configuration and UUPS upgrades are authorized by the current xMETRO owner. The ERC1967 proxy has no separate ProxyAdmin. Calls to configure or upgrade the Adapter target the **proxy**, not the implementation.

| Role | Owner call | Business permission |
| --- | --- | --- |
| METRO minter | `METRO.setMinter(account,allowed)` | `METRO.mint(to,amount)` within the fixed global cap |
| Contributor | `xMETRO.setContributor(account,allowed)` | `stakeContributor(amount,receiver)` using the caller's own METRO |
| Keeper | `xMETRO.setAutoCompoundOperator(account,allowed)` | Legacy and general auto batches |
| Reward operator | `Distributor.setOperator(account,allowed)` | `distribute` and `distributeFromBalance` |

Owners do not automatically receive these business permissions. `true` grants and `false` revokes. More than one account may be authorized. A Keeper must still respect each user's opt-in; an operator still needs USDC and/or a Distributor balance. The xMETRO core must remain a METRO minter for normal migration.

## Owner configuration

| Contract / caller | Function | Parameters and effect |
| --- | --- | --- |
| METRO owner | `setMinter(minter,allowed)` | Controls mint access; no owner setter can change the 100,000,000 METRO cap. |
| xMETRO owner | `setYThorRewardWeightBps(weightBps)` | `10,000=1x`, `20,000=2x`; values from zero to the contract technical bound. Applies to future reward deposits for all eligible active yTHOR positions, never reprices accrued rewards; no pause required. |
| xMETRO owner | `setForfeitureRecipient(newRecipient)` | Nonzero recipient for future THOR/yTHOR exit forfeitures and unvested Contributor recoveries in both builds, including existing open positions. Available while paused; same-address calls emit an update. Never changes the fixed excluded treasury, rewards, prior transfers or queued payouts. |
| xMETRO owner | `revokeContributorVesting(user,scheduleId)` | Settle one plan into free shares and recover only unvested METRO; requires an unpaused Core. |
| xMETRO owner | `setContributor(account,allowed)`; `setAutoCompoundOperator(account,allowed)` | Contributor and Keeper allowlists. |
| xMETRO owner | `setDeFiAdapter(proxy)` | Must be the current-family proxy correctly bound to this core, USDC, and METRO. Use the proxy address, not the implementation. |
| xMETRO owner | `setMigrationEscrow(escrow)`; `setRewardDistributor(distributor)` | Requires binding to this core; Distributor must use the same USDC. |
| xMETRO owner | `setDefaultMaxVestingSchedules(count)` | Default for a call with `maxSchedules=0`; not a global schedule cap. |
| xMETRO owner | `pause()`; `unpause()` | Global core pause. Normal configuration does not require pausing. |
| xMETRO owner | `emergencyDistribute(users)` | Requires the core to be paused; pays recorded USDC rewards, not METRO principal. |
| xMETRO owner | `rescueERC20(token,to,amount)` | Cannot rescue principal-backing METRO; other rescue decisions must account for reward liabilities. |
| Escrow owner | `setMigrationStartTime(timestamp)` | Unix seconds; must not be in the past. |
| Escrow owner | `setDeadlines(thorDeadline,yThorDeadline)` | Separate Unix-second deadlines, each after migration start. |
| Escrow owner | `setRatios(thorRatio,yThorRatio)` | 18-decimal fixed-point, both nonzero; can be set **once only**. `0.3928569546` encodes as `392856954600000000`. |
| Escrow owner | `setCaps(thorCap,yThorCap)` | 18-decimal METRO principal limits after conversion, not input-token counts. |
| Escrow owner | `pause()`; `unpause()`; `rescueTokens(token,to,amount)` | Escrow pause is independent; THOR and yTHOR are protected from rescue. |
| Distributor owner | `setOperator(account,allowed)` | Account sending distribution transactions. |
| Distributor owner | `setCommissionVault(vault)` | Nonzero Vault must use the same USDC, bind this Distributor, be finalized, and be unpaused. |
| Distributor owner | `setMaxCommissionSplitBps(bps)` | `0..10,000`; `100=1%`, `0` disables Vault routing. Actual payment also depends on `requiredTopUp()`. |
| Distributor owner | `rescueTokens(token,to,amount)` | Review any undistributed funds first. |
| MetroDistributor V1/V2 owner | `setOperator`; `setCommissionVault`; `setMaxCommissionSplitBps`; `rescueTokens` | Same rules as RewardDistributor. |
| MetroDistributor V1/V2 owner | `setForwarder(forwarder)` | `address(0)` skips the pull; otherwise `forwarder.token()` must equal the reward USDC. |
| MetroDistributor V1/V2 owner | `setTreasury(treasury)` | Nonzero treasury recipient. |
| MetroDistributor V1/V2 owner | `setSwapExecutor(executor)` | The deployed `SwapExecutor` that `buyback` swaps through. `address(0)` disables buybacks; otherwise the address must be a contract. The executor owner must also allow the distributor with `setCaller`. |
| SwapExecutor owner | `setCaller(caller,allowed)` | Whitelist of contracts allowed to call `swap`. |
| SwapExecutor owner | `setRouters(routerV2,oneInchRouter)` | Uniswap V2 router and 1inch v6 router. Each must be `address(0)` (route disabled) or a contract. |
| MetroDistributor V1 owner | `setPolVault(vault)` | Nonzero POL vault recipient. |
| MetroDistributor V2 owner | `setBucketBps(stakers,treasury,buyback)` | Must sum to exactly `10,000`. |
| MetroDistributor V2 owner | `setBurnAddress(burnAddress)` | Nonzero recipient of bought METRO; defaults to `0x000000000000000000000000000000000000dEaD`. |

`distribute(amount)` pulls USDC from the operator's wallet, so that wallet must hold USDC and approve the Distributor. `distributeFromBalance(amount)` spends USDC already held by the Distributor and does not need the operator's USDC approval for that call. Both require `amount>0`; USDC uses six decimals (`1_000_000 = 1 USDC`).

```text
commissionCap = grossAmount * maxCommissionSplitBps / 10,000
commission    = min(commissionCap, Vault.requiredTopUp())
coreReward    = grossAmount - commission
```

The Distributor transfers commission USDC directly to the Vault; it neither approves the Vault nor invokes a deposit callback. To clear a Vault, first set the split to zero, then call `setCommissionVault(address(0))`.

## MetroDistributor V1 / V2

`MetroDistributorV1` and `MetroDistributorV2` replace RewardDistributor as xMETRO's `rewardDistributor` and CommissionVault's `distributor`. RewardDistributor stays in the repo unchanged.

An operator distributes revenue with `distribute(maxAmount)`. It calls `forwarder.tryForward()` when a forwarder is set, then routes the contract's USDC balance minus `pendingBuyback()`, capped at `maxAmount` (`0` = no cap). Any unrouted balance stays for the next call. It reverts with `ZeroAmount` when nothing can be routed. The commission top-up runs first with the RewardDistributor formula above; the buckets split the remainder. Unlike RewardDistributor, a misconfigured Vault does not block a run: if the Vault is paused, not finalized, bound to another distributor or on a different token, `distribute` skips the top-up, emits `CommissionSkipped(vault,reason)` (`reason` is the 4-byte selector of the matching error, for example `CommissionVaultPaused`) and splits the full amount across the buckets. The Vault's `requiredTopUp()` shortfall is picked up by a later run. `setCommissionVault` and `setMaxCommissionSplitBps` still revert on such a Vault. A Vault whose view functions themselves revert still reverts `distribute`; the owner clears that with `setMaxCommissionSplitBps(0)`.

| Bucket | V1 (fixed constants) | V2 default (`setBucketBps`) |
| --- | --- | --- |
| Stakers (`xMETRO.depositRewards`) | `STAKERS_BPS = 5,000` | `stakersBps = 5,500` |
| Treasury | `TREASURY_BPS = 2,500` | `treasuryBps = 2,500` |
| Market support | `POL_LIQUIDITY_BPS = 1,500` to `polVault` as USDC; `POL_BUYBACK_BPS = 1,000` set aside for buyback | `buybackBps = 2,000` set aside for buyback |

Treasury and market-support amounts round down; stakers receive the rest, so no USDC is stranded. A zero-amount leg skips its transfer and its event. `stakersBps()` in V2 is `10,000 - treasuryBps - buybackBps`, and the constructor emits `BucketBpsUpdated` with the defaults.

The buyback share stays in the distributor and is added to `pendingBuyback()` (USDC units). Later `distribute` calls never split it again. An operator converts it to METRO with a separate call:

```solidity
buyback(uint256 amountIn, uint256 minMetroOut, uint256 deadline, bytes swapData) returns (uint256 metroOut)
```

- `amountIn` must be nonzero and at most `pendingBuyback()`; a backlog can be bought in several smaller calls. `minMetroOut` must be nonzero (`ZeroAmount`). The executor rejects a `deadline` that is not later than the block timestamp (`InvalidSwapRequest`).
- `swapData = abi.encode(bytes32 keccak256("XMETRO_SWAP_V2"), uint8 dexType, uint256 maxIn, bytes routeData)`, the Adapter's swap envelope; the executor ignores `maxIn`. The distributor forwards it to `swapExecutor()`, a separately deployed `SwapExecutor` contract (`packages/swap`), which decodes, validates and executes it and declares the swap errors named below. The owner replaces the swap logic with `setSwapExecutor` without redeploying the distributor.
- `dexType = 0`: `routeData = abi.encode(address[] path)` for the executor's `routerV2`, starting with the reward USDC and ending with METRO. dex-v3 `encodeUniswapV2SwapData({ path, maxRewardIn: amountIn })` produces this.
- `dexType = 2`: `routeData` is 1inch v6 `swap` calldata (selector `0x07ed2379`) with `srcToken` USDC, `dstToken` METRO, `dstReceiver` the SwapExecutor (read `swapExecutor()` on the distributor), `amount == amountIn`, `minReturnAmount >= minMetroOut`, no `flags & 7`, and an executor and `srcReceiver` that have code.
- Any other `dexType` (including `1`, V3) reverts with `InvalidSwapRequest`; an unset router reverts with `RouterNotSet`. An unset executor reverts with `SwapExecutorNotSet`; a distributor missing from the executor whitelist reverts with `UnauthorizedCaller`.
- The distributor approves the executor for exactly `amountIn` and clears the allowance after the call. The executor pulls `amountIn`, approves the router for exactly that amount and clears it afterwards, requires its USDC balance to drop by exactly `amountIn` and its METRO gain to equal the router-reported amount (`SwapAccountingMismatch`) and to be at least `minMetroOut` (`SlippageExceeded`), then returns the METRO to the distributor.
- The distributor measures its own METRO balance gain and reverts with its own `SlippageExceeded` when the gain is below `minMetroOut`, so a replaced executor cannot deliver less than the operator asked for.
- The METRO goes to `polVault` (V1) or `burnAddress` (V2), read when `buyback` runs, and the call emits `BuybackExecuted(recipient,usdcIn,metroOut)`.

A failed or unavailable swap never blocks `distribute`; the set-aside USDC keeps accruing. `rescueTokens` on the reward USDC lowers `pendingBuyback` to the remaining balance, which is also the owner's way to withdraw set-aside USDC.

Events per `distribute`, in order: `ForwarderPulled(forwarder,amount)`, `CommissionToppedUp(vault,amount)` or `CommissionSkipped(vault,reason)`, `TreasuryPaid(treasury,amount)`, then in V1 `PolVaultFunded(polVault,liquidityAmount)`, `PolBuybackAllocated(buybackAmount)`, then `RewardsDistributed(caller,amount,timestamp)` and always `Distributed(caller,grossAmount,commissionAmount,stakerAmount,treasuryAmount,marketSupportAmount,timestamp)`. `marketSupportAmount` is the whole market-support bucket: liquidity plus buyback in V1, the buyback share in V2. `BuybackExecuted` is emitted only by `buyback`, in its own transaction.

`ForwarderPulled.amount` is the USDC the distributor received during its own `tryForward()` call. `tryForward()` is permissionless on the forwarder, so USDC forwarded by another caller arrives without this event; indexers should take run totals from `Distributed.grossAmount`. If the forwarder's `recipient` is not the distributor, nothing is received and no `ForwarderPulled` is emitted.

Deployment: `script/DeployMetroDistributor.s.sol` (env block `DeployMetroDistributor` in `.env.example`) deploys V1 or V2, sets the forwarder, the swap executor (`DISTRIBUTOR_SWAP_EXECUTOR`, zero by default) and operators, nominates the owner and writes `deployments/<chainId>/metro-distributor-v<N>.json`. `plannedCommissionVault` and `plannedMaxCommissionSplitBps` in that file are the script inputs; they take effect only when the owner batch below runs.

```bash
FOUNDRY_PROFILE=deploy forge script script/DeployMetroDistributor.s.sol:DeployMetroDistributor --rpc-url "$ETH_RPC_URL" --broadcast
```

Before the owner batch, verify that the vault has finalized any [migration](../../../commission/README.md#migration) and is unpaused.

The owner Safe then sends, in order:

1. `distributor.acceptOwnership()`
2. `CommissionVault.setDistributor(distributor)`
3. `distributor.setCommissionVault(vault)`
4. `distributor.setMaxCommissionSplitBps(bps)`
5. `xMETRO.setRewardDistributor(distributor)`
6. `forwarder.setRecipient(distributor)` (sent by the forwarder's owner)
7. `SwapExecutor.setCaller(distributor, true)` (sent by the executor's owner; the executor is deployed first with `script/DeploySwapExecutor.s.sol`, env block `DeploySwapExecutor`)

For xMETRO commission payouts, also authorize the vault on the executor and configure its staking address and token permissions. See [payout setup and keeper calls](../../../commission/README.md#payout-tokens). A USDC-only vault can skip these steps.

## Commission code registration

New vaults start with [partner registration](../../../commission/README.md#partner-registration) restricted to the vault owner. The owner calls `ownerRegisterCode(code, payout)` for each partner. Use the `payout` in `CodeRegistered` to identify the partner wallet. The transaction sender may be the owner.

Offer public code creation only when `publicRegistrationEnabled()` and `migrationFinalized()` are true and `paused()` is false. Refresh the setting on `PublicRegistrationChanged`. Keep claims and payout settings available when only registration is closed. The [Base staging vault](../../../../deployments/staging.json) supports the switch. Read it from the active vault. The retired vault from `226639f` lacks this getter.

For imported codes, match `CodeMigrated` to the source vault and code hash. Keep the original code text and payout history. The imported cumulative and claimed amounts are starting balances. Only the difference is outstanding.

## Exit forfeiture recipient

Call `setForfeitureRecipient(newRecipient)` on Core from its current owner, with zero ETH value. A pending owner must first accept ownership. A zero destination reverts with `InvalidAddress`; an unauthorized caller reverts with `OwnableUnauthorizedAccount(caller)`. The setter changes only the address and emits `ForfeitureRecipientUpdated(oldRecipient,newRecipient)` with both addresses indexed. Construction emits the same event with an old address of zero. Setting the current address again is allowed and emits an event; pausing is not required.

The current recipient receives forfeited METRO from future THOR and yTHOR exits in either Liquid or Stake mode, including positions migrated before the update, and unvested METRO from future Contributor revocations. Existing schedules use the recipient current at revocation. No payment is made by the setter itself. Already-transferred forfeitures and existing withdrawal queues retain their original amounts, beneficiaries and unlock times. `ThorExited` and `YThorExited` keep their signatures and report the recipient used for that exit. Receiving METRO alone creates no reward-bearing shares. Transfers to a nonzero dead address do not burn supply.

At construction, the initial recipient also fixes `migrationRewardExcludedAddress`. Initialize with the intended excluded treasury, then set a different recipient if needed. Do not replace the construction parameter with a new destination unless it is also the intended excluded treasury. This setting does not force the treasury to wait 90 days or remove its normal staking rewards.

`VerifyDeployment.s.sol` checks both fields against the supplied deployment record. Run initial verification before subsequent recipient changes. An authorized later update intentionally differs from the original snapshot; retain that historical record and verify the new event and both current getters separately instead of weakening the initial checks.

## Contributor vesting revocation

Only the **current Core owner** may call `revokeContributorVesting(address user, uint256 scheduleId)`, with zero ETH value. A Contributor, schedule creator, beneficiary, Keeper, Operator, METRO owner/minter or pending Core owner has no such permission unless it is also the current Core owner. `setContributor(account,false)` only removes permission to create schedules; it does not revoke existing ones.

`scheduleId` is the zero-based array index returned through `contributorVesting(user,index)` and bounded by `contributorVestingCount(user)`. It is not the scan limit `maxSchedules`. Read the plan and `forfeitureRecipient()` before simulating the owner transaction.

At the execution timestamp, the contract calculates vested-but-unclaimed principal using the original schedule. This amount becomes ordinary, transferable xMETRO for the beneficiary; only the unvested remainder is sent as METRO to the **current `forfeitureRecipient`**. The operation requires no additional allowance or METRO minter permission, and does not mint or burn METRO. Historical USDC rewards, including fractional entitlements and rewards on a now-zero share balance, are preserved. Recovered principal stops earning future rewards; released free shares retain normal reward eligibility, including for the fixed migration-excluded treasury.

The new release is added to `claimed`, then `totalAmount` is set to that `claimed` value. The record, its start/duration, array length, other schedules and vesting cursor remain intact. Already-claimed assets and existing withdrawal queues are not changed. To withdraw the newly released free shares, the beneficiary uses `requestUnstake(amount)` and later `withdrawFree(maxRequests)`, with the normal 72-hour production / 30-minute QA cooldown; revocation itself creates no withdrawal request.

`ContributorVestingRevoked(indexed user,indexed scheduleId,released,reclaimed,indexed recipient)` reports amounts in METRO base units and the recipient used. A nonzero release also emits `UnlockedClaimedAsShares(user,Contributor,released)`. `totalAmount` after revocation is the final retained allocation, not the initial grant. Use creation/revocation events for history; `totalAmount == claimed` alone also occurs after normal full claims and does not identify revocation.

Cliff-period revocation can reclaim everything even when releasable is zero. A fully vested but unclaimed schedule can be settled with zero recovery and no zero-value METRO transfer. An out-of-range index panics with Solidity bounds code `0x32`; an already-revoked or fully processed schedule reverts with `InvalidConfiguration()`. Unauthorized callers receive `OwnableUnauthorizedAccount(caller)`, and a paused Core rejects even its owner with `EnforcedPause()`. The entrypoint is protected against reentrancy; a failed recovery transfer rolls the entire operation back.

Closed records remain in the normal scan window. If that window contains no releasable amount, an existing claim call reverts without advancing its cursor; supply a sufficiently large explicit `maxSchedules` to include later active records. No permission or scan setting changes are made by revocation. If the owner chooses the beneficiary as recipient, recovered METRO goes to that beneficiary without adding shares; if the recipient is Core itself, the METRO remains in Core. This follows the existing nonzero-address setter rules.

## Adapter configuration

All calls below are sent by the **xMETRO owner to the current Adapter proxy**. Effective configuration changes invalidate affected user auto preferences; pending rewards remain intact. Disabling Aave/Maple does not call the old protocol; reenabling verifies bindings again.

| Function | Values to supply |
| --- | --- |
| `setRouters(v2,v3,oneInch)` | Three distinct deployed Router addresses on the selected chain. Do not use a Factory or API endpoint. |
| `setSwapMetroConfig(enabled,autoEnabled)` | USDC-to-METRO strategy flags. |
| `setSwapTokenConfig(tokenOut,enabled,autoEnabled)` | Allowlisted output ERC-20. USDC and METRO cannot be ordinary Auto-Swap outputs. |
| `setAaveV3Config(pool,aUSDC,referralCode,enabled,autoEnabled)` | Matched USDC Pool/aToken pair; `referralCode` is uint16. |
| `setAaveV4Config(spoke,giver,reserveId,enabled,autoEnabled)` | Matched Spoke, official Giver, and USDC reserve ID. The Giver must be registered and active. |
| `setMapleConfig(syrupRouter,depositData,enabled,autoEnabled)` | SyrupRouter address and bytes32 deposit data; syrupUSDC is derived from the Router. |
| `upgradeToAndCall(newImplementation,data)` | UUPS implementation upgrade through the proxy. Use `0x` when no initializer call is needed. |
| `rescueERC20(token,to,amount)` | Requires the current core owner **and** a paused core. |

`enabled=true,autoEnabled=false` allows manual use but not Keeper execution. `setSwapTokenConfig`, `setAaveV3Config`, and `setMapleConfig` return a strategy ID; `setAaveV4Config` does not. A normal UUPS upgrade keeps the proxy address and increments its logic epoch. Replacing the entire proxy is a multi-transaction recovery operation: pause the core, prepare and bind the replacement, copy and read back configuration, then unpause. A new Maple proxy needs its own authorization. Existing Aave V4 user permission remains usable if Spoke/Giver are unchanged.

Protocol permissions are separate from project governance:

- Aave V4: each user calls `Spoke.setUserPositionManager(giver,true)` (or `false` to revoke). This authorizes the **Giver** as a position manager; it is not an ERC-20 allowance. The Adapter supplies USDC, so the user does not approve USDC to either contract.
- Maple: request an authorization signature for the actual Adapter proxy when it is not already permitted, then supply the encoded signature through the xMETRO action. A new proxy needs a new authorization.

## Base QA TestTokens and mocks

The new Base QA deployment uses owner-only `mint` for TestUSDC, TestTHOR, TestYTHOR, TestUSDT, TestWBTC, TestGHO, TestXAUT, TestExtraToken, and TestSyrupUSDC. Their `owner()` can be transferred in one step. METRO is the real capped token and uses `setMinter`; its deployer minter permission must be reviewed and revoked during final handover if no longer needed.

QA protocol administration is also owner-controlled: Aave V3 Pool, V4 Spoke, Giver, Maple Router, and PermissionManager expose transferable ownership for their test controls. Aave V3 aUSDC can be minted by the mock Pool on supply; its test-only `donateScaled` permission follows the Pool owner. Aave V4 supplies are internal Spoke shares, not a freely mintable ERC-20. Maple protocol deposits mint syrupUSDC shares through the mock Pool. These mock-only controls do not describe production Aave/Maple governance.

The Base QA Maple pool bitmaps are `P:deposit=16`, `P:transfer=0`, and `P:transferFrom=0`. This matches the Adapter's transferability check. Receiving TestSyrupUSDC no longer requires setting a bitmap of 16 for each recipient wallet. Deposit authorization for the actual Adapter proxy is a separate requirement and remains in effect. The pool bitmap correction was previously applied in transaction `0x21604b865a2824333c39dc471a856be5f750531c9f623f615489b9e1b9eb236c`; the October 20 readback at Base block 52,860,584 confirmed `16/0/0`. The QA deployment script now uses those same values. This source update performs no chain configuration transactions.

The Base QA branch's `integration/config/base-qa.json` contains deployment-time address and role records, not a current chain readback; the production branch keeps an unpopulated template. Later ownership or permission changes require separate transaction evidence and a verified readback. Use the matching deployed-revision ABI with existing QA addresses, and keep records from different deployments separate.

## Two-address handover

Let `A` be the project management address (possibly a multisig) and `B` the backend execution wallet. The current owner of each contract, not a random multisig signer EOA, sends its transfer/configuration transaction.

```solidity
// Configure business permissions while the deployment team still owns these contracts.
rewardDistributor.setOperator(B, true);
xMETRO.setAutoCompoundOperator(B, true);
metro.setMinter(A, true); // Only if A will mint METRO for QA; keep xMETRO as a minter.
mockPermissionManager.setPermissionAdmin(B, true); // If B will sign Base QA Maple authorizations.
// If needed, grant Contributor to the address that will create schedules.
xMETRO.setContributor(contributorAddress, true);

// Current owners send these calls after configuration; business ownership remains pending.
metro.transferOwnership(A);
xMETRO.transferOwnership(A);
escrow.transferOwnership(A);
rewardDistributor.transferOwnership(A);
```

The following calls are sent separately by A itself (or executed by the Safe at address A):

```solidity
metro.acceptOwnership();
xMETRO.acceptOwnership();
escrow.acceptOwnership();
rewardDistributor.acceptOwnership();
```

METRO, Core, Escrow and Distributor use two-step transfer. Until acceptance the old owner remains authorized; `transferOwnership(address(0))` cancels the pending nomination. Core/Escrow can hand over while paused but cannot renounce while paused. Distributor has no pause state. TestToken and Mock owners are transferred separately. A project Safe can hold ownership and mint control; the backend wallet does not need those powers. If any permission is configured after ownership transfer, A must send that call. Transfer of ownership does not revoke old Keeper, Operator, Minter, Contributor, or Mock permission-admin roles—review and revoke each obsolete allowance explicitly. In particular, revoke the temporary Maple signature admins only after B can sign the QA authorization. Do not use `renounceOwnership()` as a handover method.

## Readback checklist

After each confirmed transaction, read `owner()` from each contract and `pendingOwner()` from METRO/Core/Escrow/Distributor. Final handover requires all four owners to equal A and all four pending owners to be zero. The deployment snapshot includes `metroOwner` and `metroPendingOwner`; live readback determines final acceptance. Also read `METRO.isMinter`, `Distributor.operators`, `xMETRO.autoCompoundOperators`, `xMETRO.contributorWhitelist`, `xMETRO.yThorRewardWeightBps`, `xMETRO.migrationRewardExcludedAddress`, `xMETRO.forfeitureRecipient`, core bindings and pause status, Escrow start/deadline/ratio/cap getters, Distributor Vault/split getters, Adapter `configuration`/`strategyInfo`/`aaveV4Giver`, and each user's auto preference when relevant. For QA, also read each TestToken/Mock `owner()` and public mint rights. A local `.env` edit, UI status, or dry run does not change chain state.

## Position queries and events

THOR uses two fixed payout levels, measured from each position's `migratedAt`:

| Position age in production | Position age in Base QA | THOR exit result |
| --- | --- | --- |
| Less than 30 days | Less than 1 hour | Not eligible |
| At least 30 days and less than 90 days | At least 1 hour and less than 3 hours | 50% of converted METRO principal (`rateBps = 5000`) |
| At least 90 days | At least 3 hours | 100% of converted METRO principal (`rateBps = 10000`) |

`eligibleAt` remains the earliest exit timestamp, not the full-payout timestamp. Read `previewThorExit` from the matching deployed revision for display and quotes; do not interpolate between the milestones. Payouts round down to token base units, and forfeiture is principal minus payout. Both exit modes close the selected position once. Forfeited principal cannot be claimed later; a liquid payout is fixed when queued and remains subject to the existing 72-hour production / 30-minute QA cooldown. Source changes do not alter older immutable Core instances. yTHOR keeps its existing linear curve.

Read `thorPositionCount(user)` / `yThorPositionCount(user)` before querying `thorPositions(user, positionId)` / `yThorPositions(user, positionId)`. Each returns `(principal, migratedAt, exitedAt, exited)`. IDs start at zero independently for each user and asset, are never reused, and counts include exited positions. Out-of-range queries and exits revert with array `Panic(0x32)`. A valid premature or exited position has an ineligible preview; attempting its exit reverts with `InvalidConfiguration`.

`previewThorExit(user, positionId)` / `previewYThorExit(user, positionId)` return eligibility, rate in BPS, payout, forfeiture and eligibility timestamp. Exit calls select one of the caller's positions: `requestThorExit(positionId)`, `exitAndStakeThor(positionId)`, or `exitYThor(positionId, mode)` (`Liquid=0`, `Stake=1`). Only Liquid creates a withdrawal queue entry; queue indices are independent of position IDs. Counts and individual reads support client-side paging. `previewWithdrawableNow(user)` sums eligible open positions and Contributor value, excludes queues, and scans history; do not make claims or single-position exits depend on that aggregate call for large accounts.

`ThorPositionCreated` and `YThorPositionCreated` carry `(indexed user, indexed positionId, principal, migratedAt)`. `ThorExited` and `YThorExited` carry `(indexed user, indexed positionId, principal, payout, forfeited, rateBps, mode, exitedAt, indexed forfeitureRecipient)`. Index positions by chain ID, Core address, user, asset and position ID. The Escrow's two `hasMigrated*` getters are removed; migration availability depends on the window, caps and permissions.

## Reward accounting precision

Core tracks signed reward debt at the existing `1e24` accumulator precision. Share changes retain the full debt product. Claims, emergency payments, manual actions, and automatic batches consume only whole USDC base units and retain the fractional remainder. Zero-value claims preserve that remainder. `rewardDebt(user)` keeps its ABI and displays USDC base units, truncating negative fractions toward zero; use `claimable` / `claimableMany` for payable amounts instead of reconstructing them from the display getter. Adapter inputs and event amounts remain in token base units.

`YTHOR_EXIT_RAMP()` is a compiled duration in seconds with no Owner setter: production `126144000`, QA `43200`. Production reaches its 100% cap 1,580 days after each migration.

| Time from this position's migration | Production payout | QA time |
| --- | ---: | --- |
| 120 days | 20% | 4 hours |
| 120 days + 365 days | 40% | 7 hours |
| 120 days + 2 * 365 days | 60% | 10 hours |
| 120 days + 3 * 365 days | 80% | 13 hours |
| 120 days + 4 * 365 days or later | 100% | 16 hours or later |

Times use fixed seconds, not calendar/leap years. Intermediate payouts follow integer BPS rounding. At exit, unpaid principal goes to `forfeitureRecipient`; the position is fully closed. Liquid payouts are fixed when queued, with the existing 72-hour production / 30-minute QA cooldown. They do not increase during that cooldown.

## Treasury migration reward exclusion

Read `migrationRewardExcludedAddress()` to identify the fixed excluded wallet. Its active THOR and yTHOR migration positions earn no rewards. Normal staking, Contributor balances, free-share transfers, and migration payouts converted to staking retain rewards. `claimable` and all settlement actions still pay legitimate accrued ordinary rewards.

Let `Y` be all active yTHOR principal, `Y_excluded` that wallet's active yTHOR principal, and `T_excluded` its active THOR principal. Reward allocation uses:

```text
eligibleBase = totalShares() - Y - T_excluded
eligibleYThor = Y - Y_excluded
totalWeight = eligibleBase + floor(eligibleYThor * yThorRewardWeightBps / 10000)
```

Exclude principal before rounding. The yTHOR accumulator divides only by eligible yTHOR principal. `totalShares()` and per-user principal balances still include excluded migration backing. The sum of individually rounded weight quotes need not equal the globally rounded denominator.

`YTHOR_EXIT_START_BPS()` is `2000` and `YTHOR_EXIT_MAX_BPS()` is `10000`. Production reaches full converted principal at 1,580 days from each migration; QA at 16 hours.

The constructor initializes `forfeitureRecipient` and permanently fixes `migrationRewardExcludedAddress` from the same `forfeitureRecipient_` argument. `script/Deploy.s.sol` therefore takes two separate inputs: it constructs with `MIGRATION_REWARD_EXCLUDED_ADDRESS` and, when `FORFEITURE_RECIPIENT` differs, calls `setForfeitureRecipient(FORFEITURE_RECIPIENT)` in the same run. On mainnet the script only accepts the THOR treasury `0x7D8911eB1C72F0Ba29302bE30301B75Cec81F622` as the excluded address. The Core owner can still call `setForfeitureRecipient(newRecipient)` later; that never changes the fixed exclusion address.

Both production and Base QA allow a nonzero forfeiture recipient to be set, including while paused. The change applies to future THOR/yTHOR exits by all users, including already-created open positions, and to future Contributor revocations of existing or new schedules. It does not change the fixed excluded treasury, reward weights, accrued rewards, prior transfers or queued payouts. The treasury retains normal exit and ordinary-staking rights; its own forfeitures return to it only while it is the configured recipient. This does not enforce a 90-day treasury lock.

For a future Base QA deployment, explicitly set `BASE_QA_FORFEITURE_RECIPIENT` to the initial excluded treasury before creating the deployment plan. The script rejects missing addresses or a conflicting saved plan. Read `forfeitureRecipient()` and `migrationRewardExcludedAddress()` independently after any owner update. Source changes do not modify existing deployments; use the ABI matching the deployed revision.

Business validation failures from MetroToken, Escrow and Distributor use custom errors listed in the [function reference](../../CONTRACT_FUNCTION_REFERENCE.md#business-errors). Decode with the corresponding ABI; Core can bubble a MetroToken error, so include that ABI when reporting migration failures. External protocol/token errors and Solidity panics are not rewritten.
