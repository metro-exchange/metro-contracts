# Staging

Staging is the test copy of the Metro contracts on Base mainnet (chainId 8453). Production runs on Ethereum (chainId 1). The addresses for both live in [`deployments/`](../deployments): `staging.json` and `ethereum.json`.

Nothing in this folder changes the production contracts. Staging builds from the same `packages/` source and runs the same production deploy scripts, with the differences listed below applied to a temporary copy.

## What differs from production

| | Production (Ethereum) | Staging (Base) |
|---|---|---|
| Timers | Source values | Shortened by [`timers.patch`](timers.patch) at build time |
| Tokens | Real USDC, THOR, yTHOR, vTHOR, uTHOR | Owner-mintable test tokens, test yTHOR/uTHOR/vTHOR vaults, a faucet |
| Aave, Maple | Real protocols | Mocks from `packages/xmetro/test/mocks` |
| Uniswap V2/V3, 1inch | Real routers | Real Base routers; V2 pools seeded with test tokens |
| Owner | Safe | The "xMetro mgmt" wallet `0x0D5b2b90dc75D4c084590a24385EB2bAe714Dc4a` (seed in 1Password) |

Timer values in staging:

| Constant | Production | Staging |
|---|---|---|
| `UNSTAKE_DELAY` | 72 hours | 3 minutes |
| `THOR_EXIT_DELAY` / `THOR_EXIT_FULL_TIME` | 30 / 90 days | 3 / 9 minutes |
| `YTHOR_EXIT_DELAY` / `YTHOR_EXIT_RAMP` | 120 days / 4 years | 12 / 20 minutes |
| `CONTRIBUTOR_CLIFF` / `CONTRIBUTOR_DURATION` | 180 days / 2.5 years | 6 / 12 minutes |

`0x19b293d784331f33a8043724862E6c78CE5800ce` is the staging operator: CommissionVault operator, MetroDistributor operator, auto-compound keeper and Maple mock permission admin. The Metro worker signs with it.

## Two layers

- **Fixtures**: test tokens, protocol mocks, yTHOR/uTHOR/vTHOR, the faucet and the USDC pools for the swap outputs. Testers hold balances in them, so they are rarely redeployed. Deployed by [`script/DeployFixtures.s.sol`](script/DeployFixtures.s.sol).
- **System**: METRO, xMETRO, ThorMigrationEscrow, the DeFi adapter, MetroDistributorV1, CommissionVault, RateLimitedForwarder and the METRO/USDC pool. Redeploy it when the contracts change. It reuses the fixtures recorded in `deployments/staging.json`.

`deployments/staging.json` records each layer, the source commit of the system, deploy blocks for indexers, and older addresses under `retired`.

## Test contracts

Each staging-only contract has its own file in [`contracts/`](contracts):

| Contract | Stands in for |
|---|---|
| `TestUSDC`, `TestTHOR` | USDC, THOR |
| `TestUSDT`, `TestWBTC`, `TestGHO`, `TestXAUT` | Reward swap outputs |
| `TestExtraToken` | A token outside the swap allowlist |
| `TestYTHOR` | yTHOR: staked THOR paying USDC, which anyone adds with `addRewards` |
| `TestUTHOR` | uTHOR: staked THOR paying USDC, which anyone adds with `addRewards` |
| `TestVTHOR` | vTHOR: staked THOR |
| `TestTokenFaucet` | Hands out THOR, yTHOR, USDC, uTHOR and vTHOR to testers |

The tokens extend `ERC20Mintable` (owner-only mint) and the vaults (yTHOR, uTHOR, vTHOR) extend `TestThorVault` (ERC-4626 over TestTHOR). The Aave, Maple and syrupUSDC mocks are the ones the xmetro tests use, imported from `packages/xmetro/test/mocks`.

## Deploying

Requirements: Foundry 1.7.1, `jq`, and for live deploys either the 1Password CLI (`op`) signed in to the Thorswap vault or the seed phrase in `STAGING_MNEMONIC`. Install the package dependencies once:

```bash
(cd packages/xmetro && forge install foundry-rs/forge-std@v1.12.0 OpenZeppelin/openzeppelin-contracts@v5.5.0 --no-git)
(cd packages/commission && forge install foundry-rs/forge-std@v1.16.2 OpenZeppelin/openzeppelin-contracts@v5.6.1 --no-git)
```

Then, from the repo root:

```bash
staging/script/deploy.sh system            # rehearsal on a local fork of Base: no keys, nothing sent on-chain
staging/script/deploy.sh system --live     # deploy to Base
staging/script/deploy.sh fixtures          # rehearse a fixtures rebuild
staging/script/deploy.sh fixtures --live
staging/script/deploy.sh uthor             # rehearse replacing uTHOR alone, and the faucet, which holds its address
staging/script/deploy.sh uthor --live
staging/script/deploy.sh ythor             # rehearse replacing yTHOR alone, and the faucet, which holds its address
staging/script/deploy.sh ythor --live      # then a system deploy: the escrow holds the yTHOR address too
staging/script/deploy.sh distributor       # rehearse replacing MetroDistributorV1 and its SwapExecutor on the current system
staging/script/deploy.sh distributor --live
```

Always run the rehearsal first. It starts `anvil` on a fork of Base, deploys as the staging owner and writes the result to `staging/output/<layer>-rehearsal.json`. Set `BASE_RPC_URL` to a private RPC; the public one rate-limits.

A live deploy:

1. Refuses to run with uncommitted changes under `packages/` or `staging/`, so the recorded source commit is exact.
2. Reads the seed phrase from 1Password (`STAGING_SIGNER_OP_REF` in [`staging.env`](staging.env)), or from the `STAGING_MNEMONIC` environment variable when it is set, into a private temp file that is deleted on exit, and checks that it derives the staging owner.
3. Asks you to type `deploy`.
4. Writes the new layer into `deployments/staging.json`, moves the previous addresses to `retired.<layer>-<date>`, and saves the receipts in `staging/runs/`. Commit both.

All deploy parameters are in [`staging.env`](staging.env); fixture addresses come from `deployments/staging.json`.

### What a system deploy does

The staging vault uses the shared SwapExecutor to buy METRO and stake it for xMETRO commission payouts. The script authorizes the vault, configures the staking token, enables xMETRO and verifies each setting. The staging distributor's commission split defaults to zero. Fund the vault with TestUSDC or enable top-ups before [testing payouts](../packages/commission/README.md#payout-tokens).

1. Copies `packages/xmetro` and `packages/commission` to a temp folder and applies `timers.patch`.
2. Runs the production scripts: `packages/xmetro/script/Deploy.s.sol`, `packages/commission/script/Deploy.s.sol`, then `packages/xmetro/script/DeploySwapExecutor.s.sol` and `packages/xmetro/script/DeployMetroDistributor.s.sol` (V1).
3. Deploys RateLimitedForwarder with `cast send --create`. The production script `DeployRateLimitedForwarder.s.sol` requires a Safe owner, and the staging owner is a plain wallet.
4. Sends the owner batch that `DeployMetroDistributor` prints: binds the vault, the distributor, the forwarder and xMETRO, then unpauses the forwarder.
5. Staging-only steps: grants the new adapter the Maple mock lender permission, seeds the METRO/USDC pool (the owner is a METRO minter only for that mint), and funds the forwarder with TestUSDC.
6. Checks the bindings, confirms that [public code registration](../packages/commission/README.md#partner-registration) starts closed on the new vault and verifies that xMETRO's runtime code matches the short-timer build.

MetroDistributorV1 swaps through a deployed SwapExecutor. The executor gets both routers from `deployments/staging.json` (`external.uniswapV2Router`, `external.oneInchRouter`) and the owner batch whitelists the distributor on it. Staging buybacks use dexType 0 against the METRO/USDC V2 pair; 1inch has no route for TestUSDC and staging METRO.

### What a distributor deploy does

It replaces MetroDistributorV1 and its SwapExecutor. Stakes, the migration window and the funded forwarder carry over. Use it when only the distributor or `packages/swap` changed.

1. Runs `DeploySwapExecutor.s.sol` and `DeployMetroDistributor.s.sol` (V1) against the current xMETRO, CommissionVault and RateLimitedForwarder from `deployments/staging.json`.
2. Connects the new distributor to the vault, xMETRO, forwarder and new executor.
3. If the vault shared the old executor, moves it to the new one with the same caller permission and staking token. The script verifies the new binding before revoking the vault's old permission. It leaves separate and disabled executors, payout settings and registration unchanged.
4. Moves any TestUSDC left on the old distributor to the new one.
5. Checks every binding, then replaces `system.contracts.MetroDistributorV1` and `system.contracts.SwapExecutor` in `deployments/staging.json`. Each of the two carries its own `sourceCommit`, because `system.sourceCommit` still describes the other contracts. The old addresses go to `retired.distributor-<date>`.

Afterwards update the MetroDistributorV1 address and deploy block in the metro repo files listed below, and add the SwapExecutor where the app needs it.

To test executor replacement locally without a Base RPC, run these commands from the repository root.

```bash
(cd packages/xmetro && FOUNDRY_PROFILE=core forge build)
bash staging/test/VaultExecutor.sh
```

### After a system deploy

The Metro app does not read `deployments/staging.json` yet. Its staging addresses are copied by hand into `apps/dex-ui/src/config/metro-deployments.ts`, `packages/core/src/metro-staking.ts`, `packages/core/src/thor-migration.ts` and `packages/contracts/src/testbed-config.ts` in the metro repo. Update them, including the deploy blocks. The migration window starts again, and positions on the old contracts stay on the retired addresses.

## When `timers.patch` stops applying

`deploy.sh` stops if a change to `packages/xmetro/src/xMETRO.sol` or `XMetroCoreLogic.sol` moves the lines around the timers. Regenerate the patch from the current source:

```bash
tmp=$(mktemp -d) && mkdir "$tmp/src"
cp packages/xmetro/src/xMETRO.sol packages/xmetro/src/XMetroCoreLogic.sol "$tmp/src/"
(cd "$tmp" && git init -q && git add -A && git -c commit.gpgsign=false commit -qm base)
# edit the constants in $tmp/src to the staging values in the table above
(cd "$tmp" && git diff) > staging/timers.patch
```

Then run the rehearsal. It compares the deployed xMETRO code with the patched build, so a wrong patch fails there.

## Faucet and test vaults

The faucet never mints: the owner tops it up by minting test THOR and USDC straight to it, and can tune or drain it. yTHOR, uTHOR and vTHOR are THOR it deposits into the vault for the claimer, so it never holds vault shares and takes no part of the vault rewards.

```bash
cast send <token> "mint(address,uint256)" <faucet> <amount> --rpc-url base --mnemonic <file>
cast send <faucet> "setBaseAmounts(uint256[5])" "[1000e18,1000e18,500e18,500e18,100e6]"   # THOR, yTHOR, uTHOR, vTHOR, USDC
cast send <faucet> "setSpread(uint16)" 2000
cast send <faucet> "setCooldown(uint32)" 300
cast send <faucet> "withdraw(address,address,uint256)" <token> <to> <amount>
```

yTHOR and uTHOR pay TestUSDC to their holders when anyone calls `addRewards(amount)`, from the caller's own TestUSDC after an `approve`; vTHOR pays nothing. The faucet's vault addresses are fixed, so `deploy.sh uthor` and `deploy.sh ythor` replace the vault and the faucet together: the new faucet copies the old one's amounts, spread and cooldown and gets freshly minted stock. The old faucet and vault stay as they are: testers' shares there still redeem, and the app keeps using them until it moves to the new addresses.

The escrow takes yTHOR, and its yTHOR address is fixed too, so `deploy.sh ythor --live` is followed by `deploy.sh system --live`, which deploys a new escrow against the new yTHOR.
