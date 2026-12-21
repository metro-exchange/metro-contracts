# Contributor vesting

## One contract per grant

**One master contract registers every vesting grant on-chain.** Each contributor claims USDC, releases xMETRO and turns automatic compounding on or off directly on their own grant. Seven initial grants mean seven separate contracts under one master.

> Do not sign `metro-safe-team-vesting.json`. Both existing copies use `stakeContributor`. The deployed [vesting formula](../../../packages/xmetro/src/XMetroCoreLogic.sol) unlocks zero at the 180-day cliff, then vests over 912.5 days. The intended first payment is one sixth at six calendar months.

### Ownership and funding

| Component | Responsibility |
| --- | --- |
| Team Safe | Creates and funds grants, proposes and cancels wallet recovery, and can reclaim only unvested principal. The staging owner fills this role on Base. |
| `ContributorVestingFactory` | The master fixes the schedule rules at deployment, deploys and lists grants, and handles revocation and wallet changes by ID. |
| `ContributorVesting` | Holds ordinary staked xMETRO, enforces one lock and pays its current beneficiary. |

Use direct, non-upgradeable deployments in `packages/contributor-vesting`. The [existing xMETRO contract](../../../packages/xmetro/src/xMETRO.sol) tracks rewards and compounding by holder address. Each new grant gets a separate address, balance, start and setting, even for a repeat recipient. This costs gas once per grant and keeps reward accounting in xMETRO.

### First funding batch

The Safe stakes once, then the factory transfers shares directly from the Safe to each grant. For 5,000,000 METRO, use `T = 5,000,000 × 10^18` base units. Propose ten calls in one [atomic Safe batch](https://github.com/safe-fndn/safe-smart-account/blob/main/contracts/libraries/MultiSendCallOnly.sol).

1. `METRO.approve(xMETRO, T)` gives the staking contract the exact allowance.
2. `xMETRO.stake(T)` mints the same number of transferable shares to the Safe.
3. `xMETRO.approve(factory, T)` limits the factory to that batch.
4. Call `factory.create(id, beneficiary, allocation, start)` seven times. Each call deploys and funds one grant using `transferFrom(Safe, grant, allocation)`.

If the Safe already holds the required xMETRO, use only steps 3 and 4. Check the [ERC-20](https://eips.ethereum.org/EIPS/eip-20) transfer result and require the grant balance to increase by its exact allocation. Revert the whole creation on failure. The factory never needs custody, a METRO allowance or contributor whitelist access.

## Schedule set at deployment

**Ethereum unlocks one sixth at month 6 and finishes at month 36.** The Base testbed uses the same contract with shorter timers. Each grant has its own start and inherits the master's schedule.

### Master constructor

Set `admin`, `xMetro` and `schedule` once. The schedule fields are `unit`, `cliffLength`, `linearLength`, `unlockNumerator` and `unlockDenominator`. The linear period starts at the cliff.

| Deployment | Unit | Cliff length | Linear length | Cliff fraction | Fully vested |
| --- | --- | --- | --- | --- | --- |
| Ethereum (1) | Calendar months | 6 | 30 | 1 / 6 | Month 36 |
| Base (8453) | Seconds | 360 | 720 | 1 / 6 | Minute 18 |

`schedule()` returns the rules. `previewSchedule(start)` returns the cliff and end. Require positive lengths and `0 < numerator < denominator`. Reject unknown units, dates outside `uint64` and any violation of `start < cliff < end`. Changing rules requires a new master.

### First seven grants on Ethereum

| Milestone | Time in UTC | Principal available before withdrawals |
| --- | --- | --- |
| Start | 21 Dec 2026, 12:00 | 0 xMETRO |
| Cliff | 21 Jun 2027, 12:00 | 833,333.333333333333333330 xMETRO |
| End | 21 Dec 2029, 12:00 | 5,000,000 xMETRO |

Use the escrow's `migrationStartTime()` of `1797854400`. Add the cliff length and the sum of both lengths **separately to the original start** to get cliff `C` and end `E`. In calendar mode preserve UTC time and clamp the day to month end. A 31 Aug 2027 start gives 29 Feb 2028 and 31 Aug 2030. In seconds mode use timestamp addition.

### Principal calculation

For allocation `A` in xMETRO base units, set `U = floor(A × numerator / denominator)`. Cumulative vested principal `V(t)` includes prior releases. Use the block timestamp in seconds.

| Time | Vested principal |
| --- | --- |
| Before the cliff | `0` |
| From the cliff until the end | `U + floor((A - U) * (t - C) / (E - C))` |
| At or after the end | `A` |

Multiply before dividing with sufficient precision. Round down per grant. The seven grants unlock three base units less at the cliff than rounding once for the group. All remaining units vest at the end.

## Contributor claims and compounding

**Only the current beneficiary can take these actions.** Connect the wallet, select a grant from the master and call that grant directly. Payments always go to the current beneficiary. No Safe signature or worker is needed for either claim.

### Two independent payouts

| Grant call | What reaches the wallet |
| --- | --- |
| `claimRewards()` | Unspent USDC rewards on all shares, including locked shares, plus USDC already held by the grant. Available before the cliff. |
| `release()` | All vested, unpaid xMETRO plus any extra xMETRO, including compounded shares. The payout stays staked. |

USDC accrues from funding, regardless of the vesting start. The grant calls `xMETRO.claimRewards()`, then forwards its full USDC balance. Pending rewards stay claimable after release or revocation, even at zero shares. Released shares earn future rewards in the wallet.

Until revocation, `locked = A - V(t)`. After revocation the lock is zero. Pay `balanceOf(grant) - locked` in xMETRO. Prior releases already reduced the balance. Return zero on an empty payout and revert on a shortfall or failed transfer. To exit, the wallet separately requests unstaking and withdraws METRO after 72 hours on Ethereum or 3 minutes on Base.

> A grant with 1,000,000 locked xMETRO and 5,000 compounded xMETRO can release 5,000 before the cliff. A second release immediately pays zero. Direct share transfers are also available immediately, so always create a fresh grant for a new allocation.

### Automatic compounding starts off for each grant

- `enableAutocompound()` forwards the call to xMETRO as the grant. An authorized operator can then swap pending USDC for METRO. xMETRO credits the new shares to the grant, where they keep earning until released. Re-enable to refresh a stale strategy, even if the flag is true.
- `disableAutocompound()` stops future batches for this grant as soon as the call executes. It leaves balances, the lock, other grants and the personal wallet's preference untouched.
- `autocompound(minMetroOut, deadline, swapData)` makes a one-time swap through xMETRO with the supplied minimum and deadline. The new shares also go to the grant. The automatic setting stays unchanged.

Manual USDC claims work in either mode. If an operator compounds first, only unspent USDC remains to claim. Disable first to reserve pending USDC for a manual claim.

While xMETRO is paused, vesting continues. The beneficiary can still disable compounding. `claimRewards()` skips xMETRO and pays only USDC already held, including emergency distributions. Funding, release, revocation, new xMETRO reward claims, swaps and enabling must wait.

## On-chain registry

**The master can list all grants, active schedules or grants with compounding enabled.** Anyone can read the registry. The app can show a team overview or every grant for a connected wallet without the worker or an off-chain list.

### Register and find a grant

The admin calls `create(bytes32 id, address beneficiary, uint128 allocation, uint64 start)`. Deploy, fund and register the grant in one transaction. Return its address. Append only once after exact funding succeeds. Failed funding leaves the ID available and the registry unchanged.

Reject zero or reused IDs, zero amounts and zero starts. Allow past and future starts. Reject the zero address, the admin, the factory and its own grants as recipients at creation and on recovery. Each grant fixes its factory, token, ID, allocation, start, cliff, end and cliff fraction at creation.

- `grantById(id)` and `grantIdOf(grant)` look up either direction. A zero result means unknown. Administrative calls reject unknown IDs.
- `grantCount(wallet)` gives the number of grants currently assigned to the wallet. `grantAt(wallet, i)` returns each grant address. Keep a reverse index for constant-time removal when the wallet changes. Use the ID as the stable key because wallet positions can change.
- `listGrants(cursor, scanLimit, filter)` scans 1 to 50 entries in creation order. Return matching summaries, the next index to scan and the total registered. Start at zero and continue until the next index equals the total, even if a filtered page is empty. Read all pages at one block.

### Live grant summary

`grantSummary(id)` returns the same fields as a single row in `listGrants`. Compute the status and amounts on read. The list supports three filters.

`All` includes every grant, even after the final payment. `Active` selects grants from start inclusive to end exclusive unless revoked. The state is `Scheduled` before start and `Completed` at or after the end. `Revoked` takes precedence.

`AutoEnabled` selects by the grant's `autocompoundEnabled()`, which reads `xMETRO.autocompoundEnabled(grant)` directly. No second flag is stored. A completed grant can still be opted in. A true flag reports consent only. Execution also needs a current strategy, an available operator and pending rewards.

| Include in each summary | Values |
| --- | --- |
| Identity and timing | ID, grant, beneficiary, pending beneficiary, start, cliff, end, status, revocation time and amount returned |
| xMETRO (18 decimals) | Allocation, `vested()`, `locked()`, `releasable()` and total released including rewards. Use the total only for display. |
| Rewards and preference | Pending `xMETRO.claimable(grant)`, USDC already held (both 6 decimals) and the live compounding flag |

## Administration and Base rehearsal

**Only the admin can create and revoke grants or propose and cancel wallet recovery.** Grants accept these changes only through their master. Exclude arbitrary calls, sweeps, unstaking, changes to grant terms and admin overrides for compounding.

### Revocation and wallet recovery

- `revoke(id)` freezes vested principal at execution and returns only the then-locked xMETRO to the admin. Record the time and amount atomically with the transfer. Reject repeat revocation or a zero lock. The contributor keeps the right to claim unpaid vested shares, compounded xMETRO and USDC, even after the original end date.
- The admin calls `proposeBeneficiary(id, next)` and may replace the proposal or call `cancelRecovery(id)`. Only the proposed wallet can call `acceptBeneficiary(id)`. The current wallet keeps control until acceptance. Then clear the proposal and move just that grant's wallet index, payment rights and controls together. Preserve its ID, address, dates, balances, revocation status and compounding setting. The same rules apply after revocation.

> The Safe cannot name itself as beneficiary. Recovery moves no funds. Verify the address the Safe proposes. Once the new wallet accepts, it can claim all unpaid shares and rewards without the old wallet's approval.

### Two grants for the same wallet

At noon UTC on 21 Jun 2027, grant A from 21 Dec 2026 holds 36,000 principal plus 600 compounded xMETRO. Grant B from 21 Jan 2027 holds 12,000 principal. Both started at noon UTC.

| Grant | Auto | Vested | Releasable | Returned if the Safe revokes A now |
| --- | --- | --- | --- | --- |
| A | On | 6,000 | 6,600 | 30,000 xMETRO |
| B | Off | 0 | 0 | 0 xMETRO |

A still pays 6,600 after revocation, or 6,000 if the beneficiary already took the 600. B stays intact and unlocks 2,000 on 21 Jul 2027 at noon UTC.

### Base testbed with 3,600 xMETRO

Use the [staging owner, xMETRO and TestUSDC](../../../deployments/staging.json). Pass the [staging timers](../../../staging/README.md) to the constructor. The vesting contracts need no source patch. Start a fresh grant at funding.

1. On a local Base fork, make controlled reward deposits. Before minute 6, claim TestUSDC, enable compounding and run an operator batch. Release the extra shares. Disable, accrue again and claim TestUSDC manually.
2. With no further compounding, release 600 at minute 6, another 1,500 at minute 12 and the final 1,500 at minute 18. Check exact boundaries locally and use the actual block time on Base.
3. Revoke a fresh grant at minute 12. Expect 1,500 back to the admin. Confirm the admin cannot claim the remaining 2,100 xMETRO or pending TestUSDC. The original wallet claims both at minute 18.
4. Repeat with the admin proposing a recovery wallet after revocation. Confirm the grant still holds 2,100 xMETRO after acceptance. Only the replacement wallet can release those shares, claim rewards and toggle compounding.

The [staging schedule](https://github.com/metro-exchange/metro/blob/2669455e8946f3ca6c3855bea9574f78e5f99fbe/packages/core/src/worker-schedules.ts) tops up rewards at 00:00 UTC and compounds at 00:15 UTC daily. To verify the worker on Base, leave an opted-in grant funded across both runs. Check its new shares even if vesting has finished.

## Verification and launch checks

**All 176 tests run on 21 Dec 2026 passed.** The [contributor vesting package](../../../packages/contributor-vesting) passed 53 local tests and 5 fork tests. The existing xMETRO suites passed 87 unit tests, 27 adapter flow tests and 4 deployment tests on Ethereum and Base forks.

The Ethereum fork at block 26,680,176 used 9,363,065 gas for the ten funding calls, excluding Safe overhead. Both allowances ended at zero. The Base fork at block 73,414,072 covered both swap paths, releases at minutes 6, 12 and 18, revocation and admin-initiated wallet recovery. These were local simulations.

### Deployment checks on 21 Dec 2026

At Ethereum block [26,679,834](https://etherscan.io/block/26679834) the team Safe held 5,000,000 METRO and zero xMETRO. None of the seven wallets had built-in contributor schedules. Check [deployment addresses](../../../packages/xmetro/deployments/1/addresses.json) against live reads. Use the escrow's on-chain start because the recorded timestamp differs.

| Ethereum account | Address |
| --- | --- |
| Team Safe | `0x8F692D7abC6cDf567571276f76112Ec9A01DE309` |
| METRO | `0x5751F59EbdEFb0b4c34710eF4e29c7B1E8A31337` |
| xMETRO | `0x68C41e98772c1526C9b7de3D9C181fB19c777777` |
| USDC | `0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48` |
| Migration escrow | `0x8b0CF3e41cf0E91D1657a7de148A0555Ac598026` |

Read-only calls to xMETRO at [Ethereum block 26,679,952](https://etherscan.io/block/26679952) and [Base block 73,400,123](https://basescan.org/block/73400123) accepted an empty reward claim and both compounding controls. Both cores were unpaused. Base reported a 360-second cliff, 720-second linear period and 180-second unstaking delay.

### Compounding service

**The production auto-compound job was off.** The worker logged that `autoCompoundKeeper` was disabled at 08:23 UTC. The [indexer](https://github.com/metro-exchange/metro/blob/2669455e8946f3ca6c3855bea9574f78e5f99fbe/packages/indexer/src/definitions/metro/project.ts) reads the grant address from `AutocompoundEnabledUpdated` and [records its flag](https://github.com/metro-exchange/metro/blob/2669455e8946f3ca6c3855bea9574f78e5f99fbe/packages/indexer/src/definitions/metro/refresh.ts). The [worker](https://github.com/metro-exchange/metro/blob/2669455e8946f3ca6c3855bea9574f78e5f99fbe/apps/worker/src/auto-compound-store.ts) can discover opted-in contracts without a manual list. Show opt-in and service status separately. Verify a successful operator batch before advertising automatic execution.

### Before funding a live grant

1. Reject zero admin and token addresses at construction. Check the network, admin, xMETRO, `rewardToken()` and exact schedule. Require USDC on Ethereum and TestUSDC on Base. Reject test timers in the Ethereum deploy script. Record the master address, deployment block and schedule.
2. Test both units, invalid parameters, leap years, rounding and each boundary plus or minus one second. Repeated releases must preserve the lock. Test revocation before and after the cliff.
3. Confirm the admin cannot claim vested shares or rewards. Reject the admin as a beneficiary. Check recovery before and after revocation, duplicate IDs, funding rollback, mixed and empty pages and events. Include the grant ID, affected addresses and amounts in grant events as applicable.
4. Verify independent toggles, stale preferences, both swap paths, claimed versus compounded USDC, paused flows and claims after the last release. Test manual actions with the worker off.
5. Rehearse the Safe batch on an Ethereum fork. Check all seven recipients, amounts, dates, zero residual allowances and gas. Split into independently funded batches if needed. Arrange independent review before signing.
