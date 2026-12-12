# Metro Contracts

Smart contracts for Metro Exchange. One Foundry project per system under `packages/`; see `README.md`
for the package table and the environments.

## Rules

- The Solidity sources of the production contracts in `packages/` are audited and deployed on
  Ethereum. Do not change them. A fix or a new behaviour goes into a new contract or a new version
  next to the old one (as `MetroDistributorV1` and `V2` do), with its own tests.
- Never deploy and never broadcast. No `forge script --broadcast`, no `cast send`, on any chain,
  staging included. Write or change the script, run it as a simulation, and hand the command to a
  human.
- Never read, print or commit a private key or anything from `.env`.
- `deployments/*.json` records what is on chain. Change it only in the PR that records a deployment a
  human made.
- Staging (Base) uses short timers, test tokens and protocol mocks from `staging/`. Nothing from
  `staging/` is imported by a production package.

## Commands

Run inside the package you changed (`packages/xmetro`, `packages/commission`, `packages/swap`,
`packages/retro-rewards`):

```bash
forge build
forge test
```

A change is done when both pass in every package it touches. `packages/xmetro` compiles
`packages/swap`, so a change to `swap` also runs the `xmetro` tests. A new or changed contract comes
with tests for every revert path and every state change it adds.
