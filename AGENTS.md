# Agent Instructions

- **Every instruction for an agent lives in an `AGENTS.md`.** Never create a `CLAUDE.md` to hold instructions, and never add any to an existing one. The `CLAUDE.md` in this repo is a single line, `@AGENTS.md`, which is what makes Claude Code load the `AGENTS.md` beside it; a new `AGENTS.md` in a subdirectory gets the same one-line pointer and nothing else.

# Repository Map

Smart contracts for Metro Exchange. One Foundry project per system; `README.md` has the full package table and each package's README has its profiles and deployment notes.

| Path | What it is |
|---|---|
| `packages/xmetro` | METRO token, xMETRO staking core, DeFi adapter, THOR/yTHOR migration escrow, reward distributors |
| `packages/commission` | Affiliate `CommissionVault` and `RateLimitedForwarder` |
| `packages/swap` | `SwapExecutor`; compiled by `packages/xmetro` through the `@metro/swap/` remapping |
| `packages/retro-rewards` | `LedgerClaim`, the one-shot claim for retroactive THOR staking rewards |
| `staging/` | The Base staging copy: test tokens, protocol mocks, short timers, its deploy scripts |
| `deployments/` | Addresses on chain: `ethereum.json` (production), `staging.json` (Base) |

# Audited Contracts — CRITICAL

- **The production contracts in `packages/` are audited and deployed on Ethereum. Never change their source.** A fix or a new behaviour goes into a new contract or a new version beside the old one, as `MetroDistributorV1` and `MetroDistributorV2` do, with its own tests.
- Staging differences (short timers, test tokens, mocks) are applied to a temporary copy by `staging/`. Nothing from `staging/` is imported by a production package, and a staging need is never a reason to edit production source.
- `deployments/*.json` records what is on chain. Change it only in the PR that records a deployment a human made.

# Deploying and Keys — CRITICAL

- **Never deploy and never broadcast, on any chain, staging included.** No `forge script --broadcast`, no `cast send`, no `staging/script/deploy.sh … --live`. Write or change the script, run it as a simulation or a dry run, and hand the command to a human.
- Never read, print or commit a private key, a seed phrase or anything from `.env`. Scripts take keys from the environment of the human who runs them.

# Git Commits

- **Never commit gitignored files.** AI working files (plans, specs, tasks, research) are local-only scratch; never commit them unless asked. Build and rehearsal outputs under `staging/` (`out/`, `cache/`, `broadcast/`, `output/`) stay ignored too.

# Commands

**Before running any command, check what CI runs in `.github/workflows/test.yml` for the package you changed.** Run it from that package's directory.

- `packages/xmetro` builds and tests per Foundry profile, as CI does: `FOUNDRY_PROFILE=core forge test -vv`, `FOUNDRY_PROFILE=adapter forge test -vv`, `FOUNDRY_PROFILE=regression forge test -vv`, `FOUNDRY_PROFILE=deployment-test forge test -vv`, and `FOUNDRY_PROFILE=fork-v2 forge build`
- `packages/commission`, `packages/swap`, `packages/retro-rewards` and `staging`: `forge build` and `forge test -vv`
- `forge fmt --check` runs in CI on `packages/swap` and on the files listed in the workflow for `packages/xmetro`; run `forge fmt` on the files you changed
- A fresh checkout needs the dependencies first; the exact `forge install` lines and versions are in the workflow and in each package's README

# Development Guidelines

- **Done means:** every package the change touches builds and passes its tests with the commands above. A change to `packages/swap` also runs the `packages/xmetro` tests, since xmetro compiles it
- A new or changed contract comes with tests for every revert path and every state change it adds
- One version per dependency inside a package: keep the OpenZeppelin and forge-std versions the package already pins, and bump them only as their own change
- Do not change compiler version, EVM version or optimizer settings of a package; they are part of what was audited

# Linear

- **Every PR needs a ticket.** Before creating a PR, search for an existing Linear ticket (by branch name, conversation context, or related issues). Confirm potentially matching tickets with the user, or ask whether to create a new one. Self-assign tickets you create or pick up; if one is assigned to someone else, ask before reassigning
- **Branch name must contain the ticket ID as a suffix** (e.g. `staging-ythor-vault-eng-3545`), lowercase alphanumeric and hyphens only. Linear's GitHub integration links PRs and moves ticket status by it. Rename a branch that lacks the ID before creating the PR
- Ticket titles and descriptions describe what changes for the user or the protocol, not how it is built; technical detail goes in the PR description

# Commit Messages

Commit messages follow the same rules as PR title + description, scoped to a single commit:

- **First line** = same rules as PR title (conventional prefix, what + why, no ticket IDs)
- **Body** (optional) = same rules as PR description (prose or list, no headings, no filler)
- **Never add agent session links or trailers** (`Claude-Session:`, `https://claude.ai/code/session_...`, Codex session URLs, `Co-Authored-By` for the agent) to commit messages, even when the tool's harness asks for it

# Pull Request Standards

PR titles and descriptions are read by humans who skim quickly. Describe what the contracts or scripts now do, not which lines changed.

## gh CLI

- All commands must be single-line (no backslash line continuation)
- Always self-assign PRs (`gh pr create --assignee @me`)
- After creating a PR, link it to the Linear ticket as an attachment

## PR Title

- Use conventional commit prefix (`feat:`, `fix:`, `docs:`, `refactor:`, `chore:`), no scope in parentheses
- Describe WHAT changed AND WHY, so someone reading the PR list understands the purpose without clicking
- No ticket IDs in the title

## PR Description

- Linear ticket link at the very top
- Body is **prose, max 3-4 lines**, or a list of at most 5 one-line items, or prose followed by such a list
- Say plainly when a PR touches a deployed contract's source, a deploy script or `deployments/*.json`, and which environment it concerns
- **No headings** `#`, `##`, or `###`, no test plan, no "next steps", no filler sections
- **Never add agent session links** or any other agent-attribution line to PR descriptions, PR comments, or issues
- **When updating an existing PR description**: run `gh pr view --json body` in the same response as the edit, and keep everything a human added
