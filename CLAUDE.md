# Agent instructions

## Before any on-chain action

Applies to every deploy, owner/admin transaction, token rescue and funding transfer on staging or mainnet.

1. Run `git fetch origin` and read addresses from `origin/main:deployments/<env>.json` (`staging.json` or `ethereum.json`), for example `git show origin/main:deployments/staging.json`. Never read them from the working branch or another local checkout.
2. If `git diff HEAD...origin/main -- deployments/` shows changes, merge `origin/main` first, or stop and tell the operator.
3. Read at least one address back from the chain before sending any transaction, for example `cast call <xMETRO> "rewardDistributor()(address)"` or `cast call <CommissionVault> "distributor()(address)"`. If it does not match the file, stop and tell the operator.
4. When dex-v3 config is involved, run `git fetch origin` in dex-v3 and read `origin/main:packages/core/src/deployments.ts`, not the local checkout.
