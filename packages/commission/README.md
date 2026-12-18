# Commission Contracts

Solidity contracts for the Metro Exchange affiliate-commission system:

- **CommissionVault** holds affiliate commissions in USDC, settles per-code entitlements on a timelock, and lets affiliates claim what they have earned.
- **RateLimitedForwarder** holds a single fixed token and sweeps it to a configured recipient (the vault) whenever anyone calls `forward()`, so affiliate fee configs can point permanently at one address. Each call releases only a token-bucket slice (`dripRate` per `dripPeriod`, capped at `maxReserve`), bounding how fast funds can leave if that recipient is ever wrong or compromised.

This package was imported from [metro-exchange/contracts](https://github.com/metro-exchange/contracts) at commit `3b39477`, the revision published for external security review. It is a Foundry project whose only dependency on the other packages in this repository is the `ISwapExecutor` interface from [`packages/swap`](../swap), imported by `CommissionVault` through the remapping `@metro/swap/=../swap/`. `CommissionVault` has changed since that revision (audit fixes and payout tokens), so its bytecode differs.

## Audit scope

In scope (`contracts/`):

| File | Description |
|---|---|
| `CommissionVault.sol` | Settlement, entitlements, claims, migration, and admin. |
| `RateLimitedForwarder.sol` | Permissionless fixed-token sweeper, owner-controlled recipient, token-bucket drip. |
| `interfaces/ICommissionVault.sol` | External interface + events for the vault. |
| `interfaces/IXMetroStaking.sol` | The two xMETRO functions the vault calls (`METRO`, `stake`). |
| `interfaces/IErc20Forwarder.sol` | Shared base interface (sweep/admin surface + events) that `IRateLimitedForwarder` extends. |
| `interfaces/IRateLimitedForwarder.sol` | Adds the drip-limit surface on top of `IErc20Forwarder`. |

Test-only helpers (`test/mocks/`, in scope for context, not deployed to production):

| File | Description |
|---|---|
| `FakeUSDC.sol` | Mintable 6-decimal ERC20 used by tests and the Base testbed. |
| `FakeDistributor.sol` | Placeholder for the production revenue-distribution contract; receives surplus USDC from the vault in the testbed. |
| `PayoutTokenMocks.sol` | Mintable token, xMETRO stand-in and swap-executor stand-in for the payout-token tests. |

Out of scope:

- OpenZeppelin contracts (`lib/openzeppelin-contracts`, v5.6.1) and forge-std (`lib/forge-std`, v1.16.2), pinned in `foundry.lock`.
- The production revenue-distribution contract that `distributor` points at in production. `FakeDistributor` is only a stand-in for it here.
- The production operator and keeper run outside this repository. [Off-chain operation](#off-chain-operation) describes their responsibilities and links to a local integration example.

## Build and test

Foundry is required (`forge`, `cast`). See https://book.getfoundry.sh/getting-started/installation.

```bash
cd packages/commission
forge install foundry-rs/forge-std@v1.16.2
forge install OpenZeppelin/openzeppelin-contracts@v5.6.1

forge build
forge test
```

Compiler: solc 0.8.26, optimizer on, 200 runs (see `foundry.toml`).

## CommissionVault

### Roles

| Role | Set at | Powers |
|---|---|---|
| **owner** | `msg.sender` at deploy | Assign partner codes, open or close public registration, configure and unpause the vault, recover payout addresses after a timelock, migrate, withdraw emergency funds with `rescueToken` and transfer ownership in two steps. Intended to be a multisig. |
| **operator** | constructor | `proposeSettlement`, `processIncoming`, `distributeEligible`, `convertEligible`. A hot key run by the off-chain keeper. |
| **guardian** | constructor | `pause`, `cancelSettlement`, `cancelPayoutChange`, `distributeEligible`. A fast-reacting safety key. |
| **affiliate** | on-chain, per code | `claim`, `claimConverted`, `setPayoutToken` and `changePayoutAddress` from the code's payout wallet. |
| **anyone** | permissionless | `registerCode` when public registration is open. `activateSettlement` and `activatePayoutChange` once the relevant timelock has elapsed. |

### Partner registration

New vaults start with `publicRegistrationEnabled() == false`. The owner can assign an unbound code to a partner with `ownerRegisterCode(code, payout)`. The partner controls that code from the payout wallet. An owner changing an existing payout must use the timelocked `ownerSetPayoutAddress` flow.

Only the owner can call `setPublicRegistrationEnabled(true)` to open registration or `setPublicRegistrationEnabled(false)` to close it. Each call emits `PublicRegistrationChanged(enabled)`. Closing blocks both `registerCode(code)` and `registerCode(code, payout)` with `PublicRegistrationDisabled`. It leaves existing codes, payout changes, settlement, claims and automatic payouts active. The guardian's global pause and the migration checks still apply when registration is open.

### Design invariants

- **Entitlement is a running cumulative total, never a delta.** `proposeSettlement` sets `cumulativeAmount[code]` to a new absolute value that must be greater than or equal to the current one. Claims track `claimed[code]` cumulatively, and the claimable amount is `cumulative - claimed`. This makes settlement idempotent and re-org tolerant.
- **Address and earnings are stored in separate maps and never clobber each other.** Settlement writes only the amount, never an address. Payout changes write only the address. This decouples who gets paid from how much is owed, so a payout-address change can never move or reset an entitlement.
- **Settlement cannot assign or redirect a payout.** Public registration rejects a pending settlement (`SettlementPending`) or an existing cumulative balance (`CodeHasValue`). The owner can still assign an unbound code in either case. Neither registration path can replace an existing payout.
- **Two independent timelocks.** `settlementTimelock` gates settlement activation; `payoutTimelock` gates owner-initiated payout-address recovery. They are deliberately separate clocks.
- **Reserve accounting.** `requiredReserve() = totalOwed + _pendingIncrease - totalClaimed`. Fully paid imports increase both totals equally. The reserve covers proposed settlements and active claims. `processIncoming` forwards only the surplus to the distributor. The owner remains trusted. Its emergency `rescueToken` can move the entire balance, including reserved USDC.
- **Self-service payout changes are instant and not timelocked.** A compromised affiliate key can already drain via `claim()`, so delaying a self-service `changePayoutAddress` (sent from the current payout address) buys nothing. The timelocked path (`ownerSetPayoutAddress`) exists only for owner recovery of a lost key, and reuses the same pending slot so the guardian can veto it.
- **Batch bounds.** `MAX_BATCH_SIZE = 200` caps every batched call. `maxCodeDelta` and `maxBatchDelta` cap per-code and per-batch entitlement increases in a single settlement, limiting the blast radius of a bad settlement before the guardian can `cancelSettlement` within the timelock window.

### Lifecycle

1. **Settle.** Operator calls `proposeSettlement(codes, cumulativeAmounts)`. After `settlementTimelock`, anyone calls `activateSettlement()` to apply it. The guardian can `cancelSettlement()` during the window.
2. **Fund.** USDC arrives at the vault (via the forwarder, see below). Operator calls `processIncoming()` to forward the surplus above the reserve to the distributor.
3. **USDC claims.** An affiliate calls `claim(code)` from their registered payout address, or the operator/guardian/owner calls `distributeEligible(codes)` to push eligible USDC balances (respecting `minClaimAmount`) to each code's own registered address.
4. **Payout changes.** Affiliates self-serve via `changePayoutAddress`; owner recovery goes through `ownerSetPayoutAddress` (timelocked, guardian-vetoable, publicly activatable).

### Payout tokens

The vault accounts in six-decimal USDC. For xMETRO it buys METRO through [SwapExecutor](../swap), stakes the METRO and transfers the resulting xMETRO shares to each registered wallet. Future staking rewards follow the wallet's own xMETRO settings. The affiliate must separately opt in to compound those rewards.

#### Owner setup

1. On the executor, authorize the vault with `setCaller(vault, true)`. Authorizing the distributor alone only enables its own swaps.
2. On the vault, call `setSwapExecutor(executor, xMetro)` before enabling xMETRO. Only allow trusted, fee-free ERC20s with stable balance accounting. Tokens other than the configured xMETRO are bought directly.
3. Optionally set `setPayoutTokenMinAmount(token, amount)` in USDC base units (default zero, maximum 100 USDC). This threshold applies to both converted claim paths. `minClaimAmount` applies only to USDC.
4. Call `setPayoutTokenAllowed(token, true)`. Check the executor, staking asset, threshold and permissions before enabling codes.

To replace the executor, authorize the vault on its replacement, call `setSwapExecutor(replacement, xMetro)` and revoke authorization on the retired executor. Pass `address(0)` as the executor to stop conversions. Keep the same staking address while enabled. To change it, first disable both affected tokens, then recheck routes before re-enabling them.

#### Code selection

- The registered wallet calls `setPayoutToken(code, token)`. Zero selects USDC. A disabled preference falls back to USDC. Preferences cannot change during owner recovery.
- For a negotiated rate, bind the code to its intended wallet and call `ownerSetPayoutToken(code, xMetro)` before crediting higher earnings. The override alone does not register a wallet. Commission rates are calculated off-chain.
- An override takes precedence for the entire unpaid balance. When a forced token is disabled, payment waits. USDC claims revert and both USDC batch methods skip the code. Pay outstanding negotiated earnings before clearing the override with `ownerSetPayoutToken(code, address(0))`. This restores the saved preference.
- Read `payoutToken(codeHash)` for the effective selection. Check `payoutTokenAllowed` separately before converting a nonzero selection.

#### Conversion calls

Use the [exported ABI](../xmetro/integration/abi/CommissionVault.json). The operator calls `convertEligible(codes, quote, swapData)`. A registered wallet can call `claimConverted(code, quote, swapData)` for its own full claim.

| `ConversionQuote` field | Required value |
|---|---|
| `token` | Final payout token, including xMETRO for a staking payout |
| `usdcIn` | Exact eligible USDC total in base units |
| `minAmountOut` | Positive minimum in METRO for xMETRO payouts, or in the direct output token |
| `deadline` | Future Unix timestamp in seconds |

The operator supplies the quote for a batch. For a self-claim the registered wallet supplies it, including when the owner requires xMETRO. The vault enforces the quoted minimum. Today the caller is responsible for a fair price. A future `SwapExecutor` can add an oracle check without a vault redeployment.

The executor defines the route encoding in `swapData`. The vault checks the USDC spent and the actual assets received, then clears approvals. One batch uses one swap. Each eligible code gets its proportional share, with rounding dust going to the largest. A zero payment or short transfer reverts the entire conversion.

### Migration

Deploy the target with `IS_MIGRATION_TARGET=true` and the same USDC. While importing, public registration, claims, payout changes, settlement and surplus forwarding are disabled. Recreate global settings on the target, including roles, limits, timelocks, distributor, executor authorization, staking address, token permissions and thresholds. Stop the old keeper and incoming routing. Resolve pending settlements and payout recoveries before the snapshot.

#### From the audited USDC-only vault

1. Bind any unbound earnings to verified wallets, fund the old vault, and pay every outstanding code. `ownerDistribute` can pay amounts below the USDC minimum. Verify `totalOwed == totalClaimed`, `pendingActivationTime == 0` and `requiredReserve() == 0`. Have the guardian pause the source and verify again.
2. For each positive fully paid baseline use `seedClaimed(hashes, amounts, payouts)`. This sets both cumulative and claimed to the supplied amount. Use `ownerRegisterCode` for zero-earning registrations.
3. Independently reconcile every binding and both totals with the frozen source. This legacy path relies on the owner for completeness. Never seed unpaid amounts as claimed.

#### From this version to a future vault

1. Have the guardian pause the finalized source. Read the union of code hashes from `CodeRegistered`, `EntitlementUpdated`, `ClaimedSeeded`, `PayoutTokenOverridden` and `CodeMigrated` over its full history. Deduplicate and discard only keys whose payout, cumulative amount and override are all zero.
2. Call `seedFromVault(source, hashes)` on the target in pages. Start with 50 codes, simulate each page and split it as needed for gas. The call copies each binding, cumulative amount, claimed amount, raw preference and override, including disabled choices, unpaid balances and pre-registration overrides.
3. The first page pins one source and its revision. Do not mix in legacy seeding or manual per-code edits. If the source is unpaused or its owner changes payout state while paused, restart with a fresh target. Compare `totalOwed`, `totalClaimed`, `registeredCodeCount` and `payoutTokenOverrideCount` before moving funds.
4. Use the paused source owner's `rescueToken(usdc, target, amount)` to send the reserve and fund any shortfall. `migrateBalance` uses `transferFrom` and only works with a prior allowance. This vault has no general approval method. Verify `requiredTopUp() == 0`. Finalization checks the source, totals, counts and funding.

#### Finish either migration

The target starts with public registration closed, even if the source was open. Migration copies partner bindings. It does not copy the registration setting. Verify `publicRegistrationEnabled()` after cutover and only open registration when ready.

Call `finalizeMigration()` once, then verify the target is unpaused. Set the distributor's `setCommissionVault(target)` and verify its split. Repoint only forwarders that paid the old vault directly. Revoke the old executor caller permission, leave the old vault paused, reconcile residual USDC and switch the keeper, indexer and UI to the new address. Verify a new settlement pays only the increment.

## RateLimitedForwarder

Holds one fixed token (set immutably at deploy) and sweeps it to `recipient` on `forward()`, but meters each call through a token bucket instead of releasing the full balance. The recipient is the CommissionVault, so affiliate fee configs point at the forwarder forever and rerouting downstream is a single `setRecipient` call by the owner. The drip caps how fast funds can leave if the recipient is ever wrong or compromised, shrinking the reroute race to one bucket per period.

- **Deploys paused.** Going live is an explicit `unpause()` by the owner, which also proves the owner account controls the contract before any funds are routed to it.
- **Token-bucket drip.** The bucket refills continuously at `dripRate` tokens per `dripPeriod` seconds and is clamped at `maxReserve`. A call forwards `min(bucket, balance)` and debits the bucket by that amount; any balance above what the bucket allows stays in the forwarder until it refills. `forward()` is permissionless and reverts when nothing is currently releasable; `tryForward()` is the non-reverting variant for bundles (returns 0 when paused or empty, still reverts if the token transfer itself fails, for example a blacklisted or globally paused USDC).
- **`dripRate == 0` is the off switch.** With `dripRate == 0` the bucket is bypassed and `forward()` sweeps the full balance. The constructor and `setDripLimit` enforce `rate == 0 || period > 0`, so a non-zero rate can never pair with a zero period (division by zero).
- **Accrual tracks wall-clock, paused time excluded.** Accrual is computed from `block.timestamp - lastAccrual`. Pausing refills the bucket up to that moment and then freezes it; `unpause` resets `lastAccrual` so paused time grants no retroactive drip. `availableBalance()` previews the currently forwardable amount and returns 0 while paused.
- **Owner is set explicitly at deploy** (a Safe), so the broadcasting key never holds custody. Owner powers: `setRecipient`, `setDripLimit`, `pause`/`unpause`, `rescueToken`, `rescueETH`, and two-step ownership transfer. `setDripLimit` re-accrues the bucket under the old rate before switching parameters and re-clamps it to the new `maxReserve`.
- **Recipient guard.** The constructor and `setRecipient` reject the zero address, the forwarder itself, and the token contract.

### Known operational failure modes

Because `forward()` is permissionless and reads `recipient`/`paused` at execution time, whatever the bucket currently allows is sweepable by anyone to the current recipient. The drip bounds the blast radius: an attacker who sees a bad `recipient` can only pull `min(bucket, balance)` before the bucket is empty, and must wait a full `dripPeriod` for it to refill. Rerouting away from a recipient you no longer trust is still a race — the mitigation is to keep the forwarder swept and submit the reroute as one Safe bundle (`pause`, `setRecipient`, `unpause`) through a private relay. Setting `dripRate == 0` restores full-sweep behavior and removes this protection, so it is intended only for a deliberate drain under owner control. USDC-specific edge cases (recipient blacklisted, forwarder blacklisted, USDC globally paused) are documented inline in the contract and in the deploy runbook comments.

## Off-chain operation

The vault is driven by an off-chain keeper (an hourly cron in the Metro app) using the `operator` key. Each run, in order:

1. `activateSettlement()` if a proposal's timelock has elapsed.
2. Activate any payout-address changes whose timelock elapsed.
3. `proposeSettlement(...)` with fresh cumulative totals computed off-chain from affiliate earnings (skipped if step 1 failed, since a proposal likely still exists).
4. `processIncoming()` to forward surplus USDC to the distributor.

The USDC distribution job calls `distributeEligible`. Converted payouts need a separate keeper call. The [xMETRO keeper example](../xmetro/integration/examples/README.md#prepare-xmetro-commission-payouts) prepares and simulates a page. Integrate these steps before enabling automatic payouts.

1. Call `previewConversion(codes, token)` for each enabled payout token at the same block as the vault configuration reads. It returns the exact `usdcIn` and one eligibility flag per input code. Keep only the flagged entries. Only the first occurrence of an eligible code counts.
2. Start with 50 codes per page. Skip empty results. Quote `usdcIn` with a fresh price, route and expiry. Simulate the full call. `MAX_BATCH_SIZE` limits the entry count. Gas varies by recipient. Split costly pages and quote each separately.
3. Submit `convertEligible` and reconcile `CommissionClaimed` (USDC per code) and `CommissionsConverted` (aggregate final output). An empty eligible set is a no-op. Refresh state and requote on a changed input, expired quote or insufficient output.

## Deployment

All deploy scripts live in `script/`. Run them from `packages/commission` after `source .env`. Prefer `--account <keystore>` or `--ledger` over `--private-key`.

| Script | Deploys |
|---|---|
| `Deploy.s.sol` | CommissionVault (production). Reads addresses, limits, and timelocks from env. |
| `DeployRateLimitedForwarder.s.sol` | RateLimitedForwarder. Asserts chain id, and that owner + recipient have code, before broadcasting, and reads the drip parameters. |
| `DeployTestbed.s.sol` | FakeUSDC + FakeDistributor + CommissionVault, for live testing on Base. |

See `.env.example` for the full set of parameters.

```bash
# Dry run (no broadcast): drop --broadcast
FORWARDER_CHAIN_ID=1 FORWARDER_TOKEN=0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48 \
FORWARDER_RECIPIENT=0x<vault> FORWARDER_OWNER=0x<safe> \
FORWARDER_DRIP_RATE=<units> FORWARDER_DRIP_PERIOD=<seconds> FORWARDER_MAX_RESERVE=<units> \
forge script script/DeployRateLimitedForwarder.s.sol --rpc-url ethereum --account <keystore> --broadcast --verify
```

### Ethereum mainnet deployment

The [deployment transaction](https://etherscan.io/tx/0x9fef898686a49b1e373aef3f498c171c85470d2ddf33211aa615b849b7963921) created a fresh vault at block `26657741`. The [deployment record](../../deployments/ethereum.json) includes the source commit, runtime code hash, deployer and constructor arguments.

| Contract | Address |
|---|---|
| CommissionVault | [`0x94dFD0050F791Fc1b30e05C6454AA5863C1F71F7`](https://etherscan.io/address/0x94dFD0050F791Fc1b30e05C6454AA5863C1F71F7#code) |
| MetroDistributorV1 | `0x0B71b2DB7B3128afeE27Bf798cF343B635300ad6` |
| USDC | `0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48` |
| Previous CommissionVault | `0x415f2927F93D6C9e98aeb61b487902aB720Ce7FC` |

The deployer retained ownership. Public registration started closed. Settlement increases are capped at 10,000 USDC per code and 100,000 USDC per batch. Both timelocks are 24 hours. The initial minimum claim is zero.

The vault points to MetroDistributorV1. At deployment the distributor's `commissionVault()` was unset and its commission split was 0 bps. The vault had no funds, SwapExecutor or xMETRO configuration.

No codes or amounts were imported. Start settlement totals at zero for this vault and exclude all activity from the previous vault.

## Reporting

Please report security findings privately to the Metro Exchange team rather than opening a public issue.

## License

MIT
