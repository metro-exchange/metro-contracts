# Metro Contracts

Smart contracts for Metro Exchange. Each system lives in its own Foundry project under `packages/`, with its own compiler settings, dependencies, tests and deployment scripts. Build and test each package from its own directory.

| Package | Contents | Toolchain |
|---|---|---|
| [`packages/xmetro`](packages/xmetro) | METRO token, xMETRO staking core, DeFi adapter, THOR/yTHOR migration escrow, reward distributor | solc 0.8.38, Osaka, OpenZeppelin v5.5.0 |
| [`packages/contributor-vesting`](packages/contributor-vesting) | xMETRO grant factory, per-grant vesting, USDC rewards and compounding | solc 0.8.38, Osaka, OpenZeppelin v5.5.0, Solady v0.1.27 |
| [`packages/commission`](packages/commission) | Affiliate CommissionVault and RateLimitedForwarder | solc 0.8.26, OpenZeppelin v5.6.1 |
| [`packages/swap`](packages/swap) | `SwapExecutor` contract: validated exact-input swaps through a Uniswap V2 router or 1inch v6 for whitelisted caller contracts | pragma ^0.8.24, deployed with `packages/xmetro/script/DeploySwapExecutor.s.sol` |
| [`packages/retro-rewards`](packages/retro-rewards) | LedgerClaim one-shot claim contract for the retroactive THOR staking rewards | solc 0.8.26, Cancun, OpenZeppelin v5.6.1 |

`RewardDistributor` and its replacements `MetroDistributorV1` / `MetroDistributorV2` (xmetro) send a capped commission share of each reward distribution to `CommissionVault` (commission). The two packages only meet at that interface; neither compiles the other's sources. `packages/xmetro` compiles `packages/swap` through the `@metro/swap/` remapping; the audited `XMetroDeFiAdapter` keeps its own swap code and does not use it.

## Environments

| Environment | Chain | Addresses | Notes |
|---|---|---|---|
| Production | Ethereum (1) | [CommissionVault](deployments/ethereum.json), [xMETRO system](packages/xmetro/deployments/1/addresses.json) | The [new vault](packages/commission/README.md#ethereum-mainnet-deployment) launched with public registration closed and distributor funding disabled. |
| Staging | Base (8453) | [`deployments/staging.json`](deployments/staging.json) | Short timers, test tokens and protocol mocks; see [`staging/`](staging) |

## Working with a package

```bash
cd packages/xmetro
forge install foundry-rs/forge-std@v1.12.0
forge install OpenZeppelin/openzeppelin-contracts@v5.5.0
forge build
forge test
```

See each package's README for profiles, deployment and integration details.
