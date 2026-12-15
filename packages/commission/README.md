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
- The off-chain operator/keeper tooling. Its behavior is described below under [Off-chain operation](#off-chain-operation) so the on-chain trust assumptions are clear, but the code is not part of this repository.

## Build and test

Foundry is required (`forge`, `cast`). See https://book.getfoundry.sh/getting-started/installation.

```bash
cd packages/commission
forge install foundry-rs/forge-std@v1.16.2
forge install OpenZeppelin/openzeppelin-contracts@v5.6.1

forge build
forge test
```

Compiler: solc 0.8.26, optimizer on, 200 runs (see `foundry.toml`). The current suite is 305 tests across six files.

## CommissionVault

### Roles

| Role | Set at | Powers |
|---|---|---|
| **owner** | `msg.sender` at deploy | Admin config, unpause, owner-recovery of payout addresses (timelocked), `ownerRegisterCode` break-glass binding, migration functions, `rescueToken` (full balance, emergency withdrawal), two-step ownership transfer. Intended to be a multisig. |
| **operator** | constructor | `proposeSettlement`, `processIncoming`, `distributeEligible`. A hot key run by the off-chain keeper. |
| **guardian** | constructor | `pause`, `cancelSettlement`, `cancelPayoutChange`, `distributeEligible`. A fast-reacting safety key. |
| **affiliate** | on-chain, per code | `claim`, `registerCode`, `changePayoutAddress` for their own code. |
| **anyone** | permissionless | `activateSettlement`, `activatePayoutChange` once the timelock has elapsed. |

### Design invariants

- **Entitlement is a running cumulative total, never a delta.** `proposeSettlement` sets `cumulativeAmount[code]` to a new absolute value that must be greater than or equal to the current one. Claims track `claimed[code]` cumulatively, and the claimable amount is `cumulative - claimed`. This makes settlement idempotent and re-org tolerant.
- **Address and earnings are stored in separate maps and never clobber each other.** Settlement writes only the amount, never an address. Payout changes write only the address. This decouples who gets paid from how much is owed, so a payout-address change can never move or reset an entitlement.
- **Binding is register-only; settlement never binds a payout.** A code's payout address is set only by its affiliate (`registerCode`), or, as a break-glass, by the owner (`ownerRegisterCode`). Settlement moves `cumulativeAmount` and nothing else, so it can never bind or redirect a payout. Self-service `registerCode` is refused for any code with a pending settlement (`SettlementPending`) or an already-settled balance (`CodeHasValue`); the two guards close the full proposed-and-activated window, so a public code cannot be squatted out from under its legitimate owner before it is bound. `ownerRegisterCode` is intentionally unguarded against those two conditions because settlement never touches the payout, so the owner can always recover an unbound code.
- **Two independent timelocks.** `settlementTimelock` gates settlement activation; `payoutTimelock` gates owner-initiated payout-address recovery. They are deliberately separate clocks.
- **Reserve accounting.** `requiredReserve() = totalOwed - totalClaimed` (floored at 0). `processIncoming` forwards only the surplus above this reserve to the distributor, so the vault always retains enough USDC to cover every outstanding claim. `rescueToken` is an owner-only (multisig) emergency withdrawal that can move the full balance of any token, USDC included and below the reserve — the owner is the trust root and this is the escape hatch of last resort.
- **Self-service payout changes are instant and not timelocked.** A compromised affiliate key can already drain via `claim()`, so delaying a self-service `changePayoutAddress` (sent from the current payout address) buys nothing. The timelocked path (`ownerSetPayoutAddress`) exists only for owner recovery of a lost key, and reuses the same pending slot so the guardian can veto it.
- **Batch bounds.** `MAX_BATCH_SIZE = 200` caps every batched call. `maxCodeDelta` and `maxBatchDelta` cap per-code and per-batch entitlement increases in a single settlement, limiting the blast radius of a bad settlement before the guardian can `cancelSettlement` within the timelock window.

### Lifecycle

1. **Settle.** Operator calls `proposeSettlement(codes, cumulativeAmounts)`. After `settlementTimelock`, anyone calls `activateSettlement()` to apply it. The guardian can `cancelSettlement()` during the window.
2. **Fund.** USDC arrives at the vault (via the forwarder, see below). Operator calls `processIncoming()` to forward the surplus above the reserve to the distributor.
3. **Claim.** An affiliate calls `claim(code)` from their registered payout address, or the operator/guardian/owner calls `distributeEligible(codes)` to push everything already claimable (respecting `minClaimAmount`) to each code's own registered address.
4. **Payout changes.** Affiliates self-serve via `changePayoutAddress`; owner recovery goes through `ownerSetPayoutAddress` (timelocked, guardian-vetoable, publicly activatable).

### Payout tokens

Entitlements are always accounted in USDC. A code can be paid in another token instead: the vault swaps the owed USDC through the swap executor at payout time.

- **Whitelist.** The owner calls `setPayoutTokenAllowed(token, allowed)`. xMETRO is the token at launch.
- **Minimum.** Each payout token has its own minimum owed amount in USDC units, set by the owner with `setPayoutTokenMinAmount(token, amount)` and capped at `MAX_MIN_CLAIM_AMOUNT`. `convertEligible` and `claimConverted` use it instead of `minClaimAmount`, which applies to USDC payouts only. It is zero until set.
- **Selection.** The affiliate calls `setPayoutToken(code, token)` from the payout address; the owner can force a token with `ownerSetPayoutToken(code, token)`, which wins over the affiliate's choice. `address(0)` means USDC. `payoutToken(codeHash)` returns the token in effect, and returns `address(0)` when the selected token is no longer whitelisted.
- **Payout.** A code with a payout token cannot use `claim`, `distributeEligible` or `ownerDistribute` (the first reverts with `PaidInToken`, the other two skip it). The operator calls `convertEligible(token, codes, minAmountOut, deadline, swapData)` to pay a batch, or the affiliate calls `claimConverted(code, minAmountOut, deadline, swapData)`. A batch makes one swap and splits the output pro rata to the USDC each code was owed; the rounding remainder goes to the largest.
- **xMETRO.** When the token equals `xMetro`, the vault swaps USDC to METRO, stakes it with `xMETRO.stake` and pays out the minted xMETRO. `minAmountOut` is then in METRO. For any other token the vault swaps to that token directly.
- **Swap executor.** `setSwapExecutor(executor, xMetro)` (owner) sets both addresses. The executor is the `SwapExecutor` from `packages/swap`, whose owner must call `setCaller(vault, true)`. `swapData` uses that executor's format. Swap rules can change later by deploying a new executor and calling `setSwapExecutor` again; the vault is not redeployed.
- **Price protection.** The only bound on the swap price is the caller's `minAmountOut`, which the vault also checks against its own balance gain. The operator is trusted to pass a fair value for batches.

### Migration

`seedClaimed`, `migrateBalance`, and `finalizeMigration` (all owner-only) exist to import state from a prior vault. They are usable only while `migrationFinalized == false`, which is set at deploy from `_isMigrationTarget`. `processIncoming` is blocked until migration is finalized. Seeded codes are net-zero (`cumulative == claimed`) so the reserve stays correct, and `seedClaimed` restores each migrated code's payout address alongside its claimed baseline.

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

Each step is individually recoverable; a failed step does not abort the others, and the run reports which steps failed. The operator key can only ever move entitlements forward within `maxCodeDelta`/`maxBatchDelta` and after a timelock, and can only forward surplus above the reserve. It cannot redirect claims or drain the reserve.

## Deployment

All deploy scripts live in `script/`. Run them from the repo root after `source .env`. Prefer `--account <keystore>` or `--ledger` over `--private-key`.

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

| Contract | Address |
|---|---|
| USDC | `0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48` |
| CommissionVault | `0x415f2927F93D6C9e98aeb61b487902aB720Ce7FC` |

Deploy parameters: `maxCodeDelta` 10,000 USDC, `maxBatchDelta` 100,000 USDC, `settlementTimelock` and `payoutTimelock` 24h each. The `owner`, `operator`, `guardian`, and `distributor` are readable on-chain via the block explorer.

## Reporting

Please report security findings privately to the Metro Exchange team rather than opening a public issue.

## License

MIT
