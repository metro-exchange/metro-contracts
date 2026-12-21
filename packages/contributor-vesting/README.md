# Contributor vesting

The Safe stakes METRO once. [ContributorVestingFactory](src/ContributorVestingFactory.sol) deploys and registers a separate [ContributorVesting](src/ContributorVesting.sol) contract for each grant. The Safe funds each grant directly in xMETRO. A wallet can have several grants, each with its own start, rewards and compounding setting.

| Network | Admin | First unlock | Fully vested |
| --- | --- | --- | --- |
| Ethereum | Team Safe | 1/6 at month 6 | Month 36 |
| Base | Staging owner | 1/6 at minute 6 | Minute 18 |

The remainder vests linearly by the second. Both calendar dates use the original start in UTC and clamp to the last day of the target month. Each grant rounds down in base units and releases the final remainder at the end. See the [design and worked examples](../../docs/superpowers/specs/2026-12-21-contributor-vesting-design.md).

## Build and test

Run from the repository root with Foundry v1.7.1. These local clones keep dependencies under the ignored `lib/` directory.

```bash
cd packages/contributor-vesting
git clone --depth 1 --branch v1.16.2 https://github.com/foundry-rs/forge-std.git lib/forge-std
git clone --depth 1 --branch v5.5.0 https://github.com/OpenZeppelin/openzeppelin-contracts.git lib/openzeppelin-contracts
git clone --depth 1 --branch v0.1.27 https://github.com/Vectorized/solady.git lib/solady
forge fmt --check src script test fork
forge build --sizes
forge test -vv
```

Local tests compile [xMETRO](../xmetro/src/xMETRO.sol) from the adjacent package. They need no RPC. CI also compiles the fork tests. To run them locally, set `ETHEREUM_RPC_URL` and `BASE_RPC_URL` to endpoints with historical state.

```bash
FOUNDRY_PROFILE=fork forge test -vv
```

- Ethereum block 26,680,176 uses the team's Safe balance and the escrow start. Seven synthetic grants total 5,000,000 xMETRO. The test measures the ten funding calls, excluding Safe overhead.
- Base block 73,414,072 exercises claims, manual and operator swaps, releases, revocation and admin-initiated wallet recovery against the staging contracts.

Override the blocks with `VESTING_ETHEREUM_BLOCK` and `VESTING_BASE_BLOCK` to rehearse against newer state. Funding requires sufficient admin balances.

## Deployment and funding

The [deployment script](script/DeployContributorVesting.s.sol) checks the selected chain and reward token. It deploys only the factory. These commands simulate both configurations locally.

```bash
forge script script/DeployContributorVesting.s.sol:DeployContributorVesting --sig 'run(uint256)' 1 --rpc-url "$ETHEREUM_RPC_URL"
forge script script/DeployContributorVesting.s.sol:DeployContributorVesting --sig 'run(uint256)' 8453 --rpc-url "$BASE_RPC_URL"
```

**Do not sign the previous `stakeContributor` batch.** It uses a different vesting schedule. Before funding, independently review the contracts and check the factory's admin, tokens, `schedule()` and `previewSchedule(start)`. The first seven Ethereum grants use the migration escrow's start of `1797854400`.

For total allocation `T` in 18-decimal base units, batch these calls atomically in the Safe. Skip steps 1 and 2 when funding from existing xMETRO.

1. `METRO.approve(xMETRO, T)`
2. `xMETRO.stake(T)`
3. `xMETRO.approve(factory, T)`
4. Call `factory.create(id, beneficiary, allocation, start)` for each grant using a unique nonzero `bytes32` ID. The allocations must add up to `T`.

Check both allowances and each funded balance. Always create a new grant for another allocation. Direct transfers to an existing grant are immediately releasable.

## Using a grant

Find a wallet's grants with `grantCount(wallet)` and `grantAt(wallet, index)` on the factory. Use `grantIdOf(grant)` for the stable ID. Read amounts, dates and revocation details with `grant.summary()` or `factory.grantSummary(id)`. The factory exposes the token addresses and the unlock fraction through `xMetro()`, `rewardToken()` and `schedule()`.

For a team view, call `listGrants(cursor, scanLimit, filter)` with `All`, `Active` or `AutoEnabled`. Scan 1 to 50 entries per call, starting at zero. Follow `next` until it equals `total`, even after an empty page.

Only the beneficiary can call these functions on the grant.

- `claimRewards()` pays unspent USDC, including rewards on locked shares from funding onward. While xMETRO is paused it forwards only USDC already held by the grant.
- `release()` pays all unlocked xMETRO and extra shares, including compounded rewards. Released shares stay staked in the wallet.
- `enableAutocompound()` and `disableAutocompound()` control the grant's operator opt-in. It starts off. Execution needs an active operator and a current strategy. Enable again to refresh after a strategy change.
- `autocompound(minMetroOut, deadline, swapData)` compounds once without changing the opt-in.

## Revocation and wallet recovery

`revoke(id)` stops vesting and returns only unvested principal to the admin. A fully vested grant cannot be revoked. The beneficiary can still call `release()` for unpaid vested and compounded xMETRO and `claimRewards()` for USDC, even after the original end date.

Only the admin can propose or replace a recovery wallet with `proposeBeneficiary(id, next)` or cancel the proposal with `cancelRecovery(id)` on the factory. The current wallet keeps control until the proposed wallet calls `acceptBeneficiary(id)`. This works before and after revocation.

**Verify the recovery address.** The Safe cannot name itself as beneficiary at creation or recovery. It is trusted to choose the replacement wallet. After acceptance, that wallet can claim all unpaid shares and rewards without the old wallet's approval.
