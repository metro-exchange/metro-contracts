# retro-rewards

`LedgerClaim` pays out a fixed ledger of token amounts. Each ledger address can be paid its amount once, either by calling `claim()` itself or through an owner `distribute`. The first use is the retroactive THOR staking rewards for the paused revenue window (ledger from [metro#1744](https://github.com/metro-exchange/metro/pull/1744)), paid in USDC. Nothing in the contract is USDC- or THOR-specific: the claim token is a constructor argument.

## Contract

Constructor: `LedgerClaim(claimToken, treasury, burnVault, initialOwner)`. `claimToken`, `treasury` and `burnVault` are immutable and public. The treasury share and the buyback-and-burn share are ordinary ledger rows for the `treasury` and `burnVault` addresses, so the whole split is visible in one ledger.

Lifecycle:

1. Loading. The owner calls `load(address[] accounts, uint256[] amounts)` in batches. Each row is set once: a zero address, a zero amount, a duplicate address or mismatched array lengths revert the batch. Every row emits `Allocated(account, amount)` and adds to `totalAllocated` and `accountCount`. `claim()` and `distribute` revert with `NotFinalized()`.
2. `finalize()`. Owner only, irreversible, emits `Finalized(totalAllocated, accountCount)`. Loading is closed from here on.
3. Claiming. A ledger address calls `claim()` and receives its full allocation. The owner can call `distribute(address[] accounts)` to pay listed addresses their own amounts; addresses already paid are skipped, an address with no row reverts the batch. A recipient that cannot receive the token (for example a USDC-blacklisted address) reverts the whole `distribute` batch; resubmit without it. Every payout emits `Claimed(account, amount)` and adds to `totalClaimed`. `allocation(account)` stays readable after payment; `claimed(account)` tells whether it was paid.

Owner controls:

- `pause()` / `unpause()` block and unblock `claim()` only. `distribute`, `withdraw` and loading keep working while paused.
- `withdraw(token, to, amount)` moves any token, including the claim token, at any time and emits `Withdrawn`. It is the exit for a bug, a wrong ledger or unclaimed leftovers. If the contract holds less than is still owed, payouts revert on insufficient balance until it is topped up; ledger and claimed status are not affected.
- Ownership uses `Ownable2Step`: a transfer takes effect only when the new owner calls `acceptOwnership()`.

A mistake found before `finalize()` is fixed by deploying a new contract; rows cannot be edited or removed.

## Ledger file

```
address,amount
0x0D5b2b90dc75D4c084590a24385EB2bAe714Dc4a,100000000
```

- The header line `address,amount` is required.
- Amounts are integers in the token's smallest unit (micro-USDC for USDC).
- One row per address. If an address is owed from several sources (for example the treasury is also a staker), the file carries one row with the summed amount. Both scripts reject a file that lists the same address in two rows with amount > 0.
- Rows for `treasury` and `burnVault` must be present; the verify script fails without them.
- Rows with amount `0` are skipped by both scripts.

Files:

- `ledger/ledger.csv`: production ledger, the scripts' default path. Added once the production ledger run exists.
- `ledger/staging.csv`: Base staging test ledger.
- `test/fixtures/ledger.csv`: script tests.

## Scripts

Both scripts read the same inputs (see `.env.example`):

| Variable | Used by | Meaning |
|---|---|---|
| `CLAIM_TOKEN` | deploy, verify | Token paid out |
| `TREASURY` | deploy, verify | Treasury ledger address |
| `BURN_VAULT` | deploy, verify | Buyback-and-burn ledger address |
| `LEDGER_PATH` | deploy, verify | Ledger file, default `ledger/ledger.csv` |
| `LEDGER_CLAIM` | verify | Deployed `LedgerClaim` |

- `script/DeployLedgerClaim.s.sol` deploys `LedgerClaim` with the broadcasting account as owner and loads every non-zero row in batches of 200 (about 5M gas per batch). It does not transfer ownership, fund or finalize.
- `script/VerifyLedgerClaim.s.sol` is read-only. It exits non-zero unless `claimToken`, `treasury` and `burnVault` match the inputs, the file has treasury and burnVault rows, every file row matches `allocation(account)`, `accountCount()` equals the number of rows and `totalAllocated()` equals their sum. Since file addresses are unique and a row can be loaded only once, matching every row plus the count proves the contract holds no extra row. It then logs owner, `finalized`, `totalClaimed`, the contract's token balance and the amount still owed; those values are printed, not checked.

## Production run (Ethereum, USDC)

1. Commit the production `ledger/ledger.csv`.
2. `cp .env.example .env` and set `CLAIM_TOKEN` (USDC `0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48`), `TREASURY` and `BURN_VAULT`.
3. Deploy and load from the deployer EOA:
   ```bash
   forge script script/DeployLedgerClaim.s.sol --rpc-url ethereum --account <deployer> --broadcast --slow --verify
   ```
   If a batch fails, rerun the same command with `--resume`.
4. Set `LEDGER_CLAIM` to the logged address and verify:
   ```bash
   forge script script/VerifyLedgerClaim.s.sol --rpc-url ethereum
   ```
5. Hand ownership to the Safe from the deployer:
   ```bash
   cast send $LEDGER_CLAIM "transferOwnership(address)" <safe> --rpc-url ethereum --account <deployer>
   ```
6. The Safe calls `acceptOwnership()`.
7. The Safe signers run the verify script themselves (or review its output) and check that the logged owner is the Safe, `finalized` is false and `totalClaimed` is 0.
8. The Safe transfers `totalAllocated` USDC to the contract and calls `finalize()`. Claiming is open from then on.

The Safe must not fund the contract before it has accepted ownership and the verify script has passed. Until then the deployer EOA owns the contract and could withdraw.

## Staging run (Base, TestUSDC)

Uses the staging owner wallet `0x0D5b2b90dc75D4c084590a24385EB2bAe714Dc4a` as deployer; it stays owner, there is no handover. `ledger/staging.csv` pays 100 TestUSDC to the staging owner (to test `claim()`), 50 to the operator wallet `0x19b293d784331f33a8043724862E6c78CE5800ce`, 25 to the treasury row `0x7D8911eB1C72F0Ba29302bE30301B75Cec81F622` and 20 to the burnVault row `0x000000000000000000000000000000000000dEaD` (195 TestUSDC in total).

1. Set in `.env`:
   ```bash
   CLAIM_TOKEN=0x4CE9c2d2e9655793C06cb1087c3aCED034c0f7Aa
   TREASURY=0x7D8911eB1C72F0Ba29302bE30301B75Cec81F622
   BURN_VAULT=0x000000000000000000000000000000000000dEaD
   LEDGER_PATH=ledger/staging.csv
   ```
2. Deploy and load:
   ```bash
   forge script script/DeployLedgerClaim.s.sol --rpc-url base --mnemonic <file> --broadcast --slow --verify
   ```
3. Set `LEDGER_CLAIM` and run `forge script script/VerifyLedgerClaim.s.sol --rpc-url base`.
4. Fund and finalize from the staging owner:
   ```bash
   cast send 0x4CE9c2d2e9655793C06cb1087c3aCED034c0f7Aa "mint(address,uint256)" $LEDGER_CLAIM 195000000 --rpc-url base --mnemonic <file>
   cast send $LEDGER_CLAIM "finalize()" --rpc-url base --mnemonic <file>
   ```
5. Claim from the staging owner wallet, then distribute the rest:
   ```bash
   cast send $LEDGER_CLAIM "claim()" --rpc-url base --mnemonic <file>
   cast send $LEDGER_CLAIM "distribute(address[])" "[0x19b293d784331f33a8043724862E6c78CE5800ce,0x7D8911eB1C72F0Ba29302bE30301B75Cec81F622,0x000000000000000000000000000000000000dEaD]" --rpc-url base --mnemonic <file>
   ```

## Build and test

```bash
forge install foundry-rs/forge-std@v1.16.2
forge install OpenZeppelin/openzeppelin-contracts@v5.6.1
forge fmt --check
forge build --sizes
forge test -vv
```
