# Swap executor

`src/SwapExecutor.sol` is a deployed contract that runs exact-input swaps through a Uniswap V2 router or the 1inch v6 aggregation router for a whitelist of caller contracts. Consumers hold only its address, so the swap logic (routes, price checks) can be replaced by deploying a new executor and pointing the consumer at it; the consumer itself is not redeployed.

```solidity
usdc.forceApprove(address(executor), amountIn);
executor.swap(usdc, metro, amountIn, minOut, deadline, swapData);
```

`swap` pulls `amountIn` of `tokenIn` from the caller, swaps, and sends the measured `tokenOut` gain back to the caller. The executor holds no tokens between calls. Consumers import `src/ISwapExecutor.sol`.

Owner functions (`Ownable2Step`):

| Function | Effect |
| --- | --- |
| `setCaller(caller, allowed)` | Adds or removes a contract from the whitelist. `swap` reverts with `UnauthorizedCaller` for any other sender. |
| `setRouters(routerV2, oneInchRouter)` | Each must be `address(0)` (route disabled) or a contract (`RouterNotContract`). Also set in the constructor. |

`swapData = abi.encode(bytes32 keccak256("XMETRO_SWAP_V2"), uint8 dexType, uint256 maxIn, bytes routeData)`, the same envelope `XMetroDeFiAdapter` accepts. The executor ignores `maxIn`; the field stays so the Adapter's encoder produces valid swap data.

The [commission vault](../commission/README.md#conversion-calls) binds its own quote to the exact USDC input and final payout token. For xMETRO commissions the executor buys METRO. The vault stakes it and verifies each payout in xMETRO shares.

| `dexType` | `routeData` | Checks |
| --- | --- | --- |
| `0` | `abi.encode(address[] path)` | at least two hops, starts with `tokenIn`, ends with `tokenOut` |
| `2` | 1inch v6 `swap` calldata (selector `0x07ed2379`) | `srcToken`, `dstToken`, `dstReceiver == address(executor)`, `amount == amountIn`, `minReturnAmount >= minAmountOut`, `flags & 7 == 0`, 1inch executor and `srcReceiver` have code, executor data is not empty |

Every call also requires a nonzero `amountIn`, a nonzero `minAmountOut` and a `deadline` later than the block timestamp. The executor approves the router for exactly `amountIn` and clears the allowance afterwards. It reverts unless its `tokenIn` balance dropped by exactly `amountIn`, the `tokenOut` balance gain equals the router-reported amount, and that gain is at least `minAmountOut`. `swap` is `nonReentrant`, returns nothing and emits no event; the consumer measures its own `tokenOut` gain.

Errors: `UnauthorizedCaller`, `InvalidCaller`, `InvalidSwapRequest`, `RouterNotSet` (the selected router is the zero address), `RouterNotContract`, `SwapAccountingMismatch`, `SlippageExceeded`.

The executor does not restrict token pairs: a whitelisted caller can swap any token it approves. A consumer should check its own `tokenOut` balance gain against its minimum, as `MetroDistributorBase.buyback` does, so that a replaced executor cannot deliver less.

## Consumers

- `packages/xmetro/src/MetroDistributorBase.sol` (`buyback`, executor set with `setSwapExecutor`), through the remapping `@metro/swap/=../swap/` and `allow_paths = ["../swap"]` in `packages/xmetro/foundry.toml`.
- `packages/commission/contracts/CommissionVault.sol` (`convertEligible` and `claimConverted`, executor set with `setSwapExecutor`), through the same remapping and `allow_paths` in `packages/commission/foundry.toml`. The commission package compiles without `via_ir`, so it imports only `ISwapExecutor.sol`; its tests use a mock executor, and `packages/xmetro/test/core/CommissionVaultConversion.integration.t.sol` runs the vault against this executor and xMETRO.

`XMetroDeFiAdapter` is audited and keeps its own copy of this logic.

## Deployment

`packages/xmetro/script/DeploySwapExecutor.s.sol` (env block `DeploySwapExecutor` in `packages/xmetro/.env.example`) deploys the executor with its owner and routers and writes `deployments/<chainId>/swap-executor.json`. The owner then calls `setCaller(consumer, true)` for each consumer.

## Tests

```bash
cd packages/swap
forge install foundry-rs/forge-std@v1.12.0
forge install OpenZeppelin/openzeppelin-contracts@v5.5.0
forge test
```

`test/mocks/` and `test/SwapData.sol` (swap-data builders) are also imported by the `packages/xmetro` tests.
