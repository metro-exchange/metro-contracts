#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../script/bindings.sh
source "$ROOT/staging/script/bindings.sh"

work="$(mktemp -d /tmp/vault-executor.XXXXXX)"
RPC_URL="$work/anvil.ipc"
anvil --host 127.0.0.1 --port 0 --ipc "$RPC_URL" --silent &
pid=$!
cleanup() {
  kill "$pid" 2>/dev/null || true
  wait "$pid" || true
  if [[ -S "$RPC_URL" ]]; then unlink "$RPC_URL"; fi
  rmdir "$work"
}
trap cleanup EXIT
for _ in {1..50}; do [[ -S "$RPC_URL" ]] && break; sleep 0.1; done
[[ -S "$RPC_URL" ]] || die "local Anvil did not start"
owner="$(cast rpc --rpc-url "$RPC_URL" eth_accounts | jq -er '.[0]')"
zero=0x0000000000000000000000000000000000000000

send() {
  cast send --json --rpc-url "$RPC_URL" --unlocked --from "$owner" "$@" | jq -e 'select(.status == "0x1")'
}

deploy() {
  local code args
  code="$(jq -er .bytecode.object "$ROOT/packages/xmetro/out-core/$1.json")"
  shift
  args="$(cast abi-encode "$@")"
  send --create "$code${args#0x}" | jq -er .contractAddress
}

deploy_executor() {
  deploy SwapExecutor.sol/SwapExecutor 'constructor(address,address,address)' "$owner" "$zero" "$zero"
}

metro="$(deploy XMetroCore.adapter.t.sol/CoreFlowToken 'constructor(string,string,uint8)' Metro METRO 18)"
usdc="$(deploy XMetroCore.adapter.t.sol/CoreFlowToken 'constructor(string,string,uint8)' USDC USDC 6)"
xmetro="$(deploy xMETRO.sol/xMETRO 'constructor(address,address,address,address,uint256)' "$owner" "$metro" "$usdc" "$owner" 20000)"
vault="$(deploy CommissionVault.sol/CommissionVault 'constructor(address,address,address,address,uint256,uint256,bool,uint256,uint256)' \
  "$usdc" "$owner" "$owner" "$owner" 100 1000 false 3600 3600)"
old="$(deploy_executor)"
new="$(deploy_executor)"
other="$(deploy_executor)"

bind_vault_executor "$vault" "$old" "$xmetro" true
send "$vault" 'setPayoutTokenAllowed(address,bool)' "$xmetro" true >/dev/null
replace_shared_vault_executor "$vault" "$old" "$new"
expect "shared vault" "$(call "$vault" 'swapExecutor()(address)')" "$new"
expect "new authorization" "$(call "$new" 'callers(address)(bool)' "$vault")" true
expect "retired authorization" "$(call "$old" 'callers(address)(bool)' "$vault")" false
expect "staking token" "$(call "$vault" 'xMetro()(address)')" "$xmetro"
expect "xMETRO payouts" "$(call "$vault" 'payoutTokenAllowed(address)(bool)' "$xmetro")" true

replace_shared_vault_executor "$vault" "$old" "$other"
expect "separate executor" "$(call "$vault" 'swapExecutor()(address)')" "$new"
expect "separate executor keeps permission" "$(call "$new" 'callers(address)(bool)' "$vault")" true
expect "replacement stays unauthorized" "$(call "$other" 'callers(address)(bool)' "$vault")" false

send "$new" 'setCaller(address,bool)' "$vault" false >/dev/null
send "$vault" 'setPayoutTokenAllowed(address,bool)' "$xmetro" false >/dev/null
replace_shared_vault_executor "$vault" "$new" "$old"
expect "replacement while disabled" "$(call "$vault" 'swapExecutor()(address)')" "$old"
expect "revoked caller stays revoked" "$(call "$old" 'callers(address)(bool)' "$vault")" false
expect "disabled xMETRO stays disabled" "$(call "$vault" 'payoutTokenAllowed(address)(bool)' "$xmetro")" false

send "$vault" 'setSwapExecutor(address,address)' "$zero" "$xmetro" >/dev/null
replace_shared_vault_executor "$vault" "$old" "$new"
expect "disabled executor" "$(call "$vault" 'swapExecutor()(address)')" "$zero"
expect "disabled vault stays unauthorized" "$(call "$new" 'callers(address)(bool)' "$vault")" false
