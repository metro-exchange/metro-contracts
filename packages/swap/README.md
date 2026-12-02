# Swap library

`src/SwapExecutor.sol` is an internal Solidity library for exact-input swaps through a Uniswap V2 router or the 1inch v6 aggregation router. The calling contract holds the input token; the library is compiled into it, so there is nothing to deploy.

```solidity
uint256 amountOut = SwapExecutor.swapExactIn(
    SwapExecutor.Request({tokenIn: usdc, tokenOut: metro, amountIn: amountIn, minAmountOut: minOut, deadline: deadline}),
    routerV2,
    oneInchRouter,
    swapData
);
```

`swapData = abi.encode(bytes32 keccak256("XMETRO_SWAP_V2"), uint8 dexType, uint256 maxIn, bytes routeData)`, the same envelope `XMetroDeFiAdapter` accepts.

| `dexType` | `routeData` | Checks |
| --- | --- | --- |
| `0` | `abi.encode(address[] path)` | at least two hops, starts with `tokenIn`, ends with `tokenOut` |
| `2` | 1inch v6 `swap` calldata (selector `0x07ed2379`) | `srcToken`, `dstToken`, `dstReceiver == address(this)`, `amount == amountIn`, `minReturnAmount >= minAmountOut`, `flags & 7 == 0`, executor and `srcReceiver` have code, executor data is not empty |

Every call also requires `amountIn <= maxIn`, a nonzero `minAmountOut` and a `deadline` later than the block timestamp. The library approves the router for exactly `amountIn` and clears the allowance afterwards. It reverts unless the caller's `tokenIn` balance dropped by exactly `amountIn`, the `tokenOut` balance gain equals the router-reported amount, and that gain is at least `minAmountOut`.

Errors: `InvalidSwapRequest`, `RouterNotSet` (the selected router is the zero address), `SwapAccountingMismatch`, `SlippageExceeded`.

The library does not check who calls it or whether the routers are trusted. The consumer owns access control and router configuration.

## Consumers

- `packages/xmetro/src/MetroDistributorBase.sol` (`buyback`), through the remapping `@metro/swap/=../swap/` and `allow_paths = ["../swap"]` in `packages/xmetro/foundry.toml`.

`XMetroDeFiAdapter` is audited and keeps its own copy of this logic.

## Tests

```bash
cd packages/swap
forge install foundry-rs/forge-std@v1.12.0
forge install OpenZeppelin/openzeppelin-contracts@v5.5.0
forge test
```

`test/mocks/` and `test/SwapData.sol` (swap-data builders) are also imported by the `packages/xmetro` tests.
