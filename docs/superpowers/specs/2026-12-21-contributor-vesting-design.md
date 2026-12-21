# Contributor vesting

## One contract per grant

**The team Safe creates a new vesting contract for every grant.** Seven initial grants mean seven contracts. A second grant to the same wallet gets its own address, start, balance and compounding setting. The first grant stays unchanged.

> Do not sign `metro-safe-team-vesting.json`. Both existing copies use `stakeContributor`. The deployed [vesting formula](../../../packages/xmetro/src/XMetroCoreLogic.sol) unlocks zero at the 180-day cliff, then vests over 912.5 days. The intended first payment is one sixth at six calendar months.

### Ownership and funding

| Component | Responsibility |
| --- | --- |
| Team Safe | Approves funding, creates grants, revokes unvested shares and starts wallet recovery. |
| `ContributorVestingFactory` | The master contract deploys each grant, lists the team's grants and routes Safe actions by ID. |
| `ContributorVesting` | Holds ordinary staked xMETRO. Enforces the lock and pays its current beneficiary. |

Use a separate `packages/contributor-vesting` project with direct, non-upgradeable deployments. Keep the [deployed xMETRO contract](../../../packages/xmetro/src/xMETRO.sol) unchanged. It tracks USDC rewards and compounding by holder address. A pooled contract would have to divide rewards itself and would share a single compounding preference. Separate deployments cost more gas once and keep those choices independent.

### First funding batch

The Safe stakes once, then the factory transfers shares directly from the Safe to each grant. For 5,000,000 METRO, use `T = 5,000,000 × 10^18` base units. Propose ten calls in one [atomic Safe batch](https://github.com/safe-fndn/safe-smart-account/blob/main/contracts/libraries/MultiSendCallOnly.sol).

1. `METRO.approve(xMETRO, T)` gives the staking contract the exact allowance.
2. `xMETRO.stake(T)` mints the same number of transferable shares to the Safe.
3. `xMETRO.approve(factory, T)` limits the factory to that batch.
4. Call `factory.create(id, beneficiary, allocation, start)` seven times. Each call deploys and funds one grant using `transferFrom(Safe, grant, allocation)`.

If the Safe already holds the required xMETRO, use only steps 3 and 4. Check the [ERC-20](https://eips.ethereum.org/EIPS/eip-20) transfer result and require the grant balance to increase by its exact allocation. Revert the whole creation on failure. The factory never needs custody, a METRO allowance or contributor whitelist access.

## Schedule and withdrawals

**Every grant unlocks one sixth at month 6.** The remaining five sixths vest continuously, by the second, through month 36. Each grant has its own start.

### First seven grants

| Milestone | Time in UTC | Principal available before withdrawals |
| --- | --- | --- |
| Start | 21 Dec 2026, 12:00 | 0 xMETRO |
| Cliff | 21 Jun 2027, 12:00 | 833,333.333333333333333330 xMETRO |
| End | 21 Dec 2029, 12:00 | 5,000,000 xMETRO |

Use the escrow's `migrationStartTime()` of `1797854400` for this group. The factory adds 6 and 36 UTC calendar months directly to the start to get cliff `C` and end `E`. Preserve the time of day and use the month's last day when needed. A 31 Aug 2027 start gives a 29 Feb 2028 cliff and a 31 Aug 2030 end.

### Principal calculation

Let `A` be the fixed allocation in 18-decimal xMETRO base units, `U = floor(A / 6)` and `t` the block timestamp. The cumulative vested principal `V(t)` includes prior withdrawals.

| Time | Vested principal |
| --- | --- |
| Before the cliff | `0` |
| From the cliff until the end | `U + floor((A - U) * (t - C) / (E - C))` |
| At or after the end | `A` |

Multiply before dividing with sufficient precision. Round down per grant. The seven grants together unlock three base units less at the cliff than rounding the pooled amount once. All remaining units vest at the end. Using `180 / 1095` would unlock only 16.4384%.

### What the beneficiary can take

While active, `locked = A - V(t)`. After revocation, `locked = 0`. The beneficiary calls `release()` to receive the current xMETRO balance minus the lock. The balance already reflects prior releases. Return zero if nothing is available and revert if the balance falls below the lock.

Compounded shares and direct transfers are immediately available, even before the cliff. **Never send a new allocation to an existing grant.** Released xMETRO stays staked. Its holder can separately request unstaking and withdraw METRO after the 72-hour cooldown.

## Rewards, revocation and wallet recovery

**The beneficiary owns all rewards, even on locked shares.** Each grant earns from the time it receives xMETRO. Backdating advances the vesting schedule only. A future start also leaves rewards available from funding.

### Two ways to use rewards

- **Take USDC.** The beneficiary calls `claimRewards()`. The grant claims from xMETRO and forwards its entire USDC balance, including any emergency distribution. Pending rewards stay with the grant after transfers, even when it holds zero shares. Keep claims independent of releases and revocation.
- **Compound.** An authorized operator can swap pending USDC for METRO and credit extra xMETRO to the grant. The extra shares keep earning there until the beneficiary calls `release()` to move them to their wallet. Manual claims remain available for any unspent USDC.

Automatic compounding is off by default. The beneficiary calls `setAutocompound(bool)` on each grant. Forward `enableAutocompound()` even if already enabled to refresh an outdated strategy preference. Forward `disableAutocompound()` to opt out.

For a one-time swap without the worker, let the beneficiary call the same grant's `autocompound(minMetroOut, deadline, swapData)`. Forward only to xMETRO and keep the minimum output and deadline intact. This leaves the automatic setting unchanged.

While xMETRO is paused, vesting time continues. Funding, release, revocation, new core claims, swaps and enabling compounding must wait. The beneficiary can still disable compounding and collect USDC already held by the grant by skipping the core claim.

### Safe controls

- **Revoke one grant.** `revoke(id)` freezes vested principal at execution and returns only the then-locked xMETRO to the Safe. Record the time and amount atomically with the transfer. Reject repeat revocation or a zero lock. Leave vested shares and all rewards available to the beneficiary, even if they need to recover their wallet first.
- **Recover one grant.** The Safe calls `proposeBeneficiary(id, next)` on the factory. It can replace the proposal or call `cancelRecovery(id)`. Only the proposed wallet can call `acceptBeneficiary(id)`. The old wallet retains access until acceptance. No old signature is required. Clear the proposal and move the registry entry and payment rights together. Preserve the schedule, revocation status and compounding setting. Recovery remains available after revocation.

> The 3-of-5 Safe can redirect all unpaid assets through recovery. Acceptance checks access to the new wallet. It cannot verify the owner's identity or recover funds already paid out.

## Managing multiple grants

**The master lists every grant and manages each one by ID.** The app can show a team overview or just the grants for a connected wallet. The worker is unnecessary for either view, vesting, releases, recovery or USDC claims.

### Factory and grant records

Fix the Safe and xMETRO addresses at deployment. Verify `rewardToken()` is USDC. Only the Safe may create or revoke grants and propose or cancel recovery through the factory. Each grant accepts administrative calls only from its factory. Reserve release, claim, manual compounding and opt-in controls for the current beneficiary. Exclude arbitrary calls, sweeps, unstaking and changes to grant terms.

- `create(bytes32 id, address beneficiary, uint128 allocation, uint64 start)` returns the grant address. Reject zero or reused IDs, zero amounts, zero starts and timestamps that overflow `uint64`. Reject the zero address, factory and its grants as recipients, including during recovery. Support past and future starts. Store allocation, start, cliff and end as immutable values.
- `grantById(id)`, `grantCount(wallet)` and `grantAt(wallet, i)` expose grants, including revoked ones. Keep a reverse index for constant-time removal on recovery. Use the ID as the stable key because positions in the wallet list can change.
- `listGrants(offset, limit)` returns up to 50 entries in creation order and the total count. Include the ID, grant address, beneficiary, dates, allocation, vested and locked principal, released and releasable shares, pending and held USDC, compounding flag and revocation time. Filter for outstanding locks with `locked > 0`. Keep completed and revoked grants visible for unpaid balances.

Track total shares released, including rewards, for display only. Expose `vested()`, `locked()` and `releasable()`. Show `xMETRO.claimable(grant)` separately from USDC held by the grant. USDC has six decimals.

### Two grants for the same wallet

At noon UTC on 21 Jun 2027, grant A from 21 Dec 2026 holds 36,000 principal plus 600 compounded xMETRO. Grant B from 21 Jan 2027 holds 12,000 principal. Both started at noon UTC.

| Grant | Vested | Releasable | Returned if the Safe revokes A now |
| --- | --- | --- | --- |
| A | 6,000 | 6,600 | 30,000 xMETRO |
| B | 0 | 0 | 0 xMETRO |

A still pays 6,600 after revocation, or 6,000 if the beneficiary already took the 600. B stays intact and unlocks 2,000 on 21 Jul 2027 at noon UTC.

## Ethereum launch checks

**The existing xMETRO suites passed 107 tests.** These covered 87 unit tests and 20 adapter flow tests. The proposed vesting contracts still need implementation and testing.

### Production status on 21 Dec 2026

Ethereum block [26,679,834](https://etherscan.io/block/26679834) showed 5,000,000 METRO and zero xMETRO in the team Safe. Each of the seven wallets had zero built-in contributor schedules. Check [deployment addresses](../../../packages/xmetro/deployments/1/addresses.json) against live reads. Use the escrow's on-chain start because the recorded timestamp differs.

| Ethereum account | Address |
| --- | --- |
| Team Safe | `0x8F692D7abC6cDf567571276f76112Ec9A01DE309` |
| METRO | `0x5751F59EbdEFb0b4c34710eF4e29c7B1E8A31337` |
| xMETRO | `0x68C41e98772c1526C9b7de3D9C181fB19c777777` |
| USDC | `0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48` |
| Migration escrow | `0x8b0CF3e41cf0E91D1657a7de148A0555Ac598026` |

### Compounding service

**The production auto-compound job was off.** The worker logged that `autoCompoundKeeper` was disabled at 08:23 UTC. The [indexer](https://github.com/metro-exchange/metro/blob/2669455e8946f3ca6c3855bea9574f78e5f99fbe/packages/indexer/src/definitions/metro/project.ts) reads the grant address from `AutocompoundEnabledUpdated` and [records its flag](https://github.com/metro-exchange/metro/blob/2669455e8946f3ca6c3855bea9574f78e5f99fbe/packages/indexer/src/definitions/metro/refresh.ts). The [worker](https://github.com/metro-exchange/metro/blob/2669455e8946f3ca6c3855bea9574f78e5f99fbe/apps/worker/src/auto-compound-store.ts) can discover opted-in contracts without a manual list. Show opt-in and service status separately. Verify a successful operator batch before advertising automatic execution.

### Before funding

1. Test dates at each boundary and one second either side, leap years, rounding, prior releases and two grants for one wallet. Check that releases always preserve the lock.
2. Test permissions, duplicate IDs, failed funding, recovery, paused flows, revocation around the cliff, stale preferences, both compounding paths and rewards after the last release.
3. Emit and verify creation, release, reward, revocation and recovery events with the grant ID, affected addresses and amounts where applicable. Check both registry views after recovery.
4. Rehearse the full Safe batch on an Ethereum fork. Check all seven recipients and amounts, exact dates, zero residual allowances and gas. If necessary, split into independently funded batches. Arrange independent review of the contracts before signing.
