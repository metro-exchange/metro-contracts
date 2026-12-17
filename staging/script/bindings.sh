#!/usr/bin/env bash

die() { echo "error: $*" >&2; exit 1; }
lower() { tr '[:upper:]' '[:lower:]' <<<"$1"; }
call() { cast call --rpc-url "$RPC_URL" "$@" | awk '{print $1}'; }
expect() { [[ "$(lower "$2")" == "$(lower "$3")" ]] || die "check failed: $1 is $2, expected $3"; }

bind_vault_executor() {
  local vault="$1" executor="$2" xmetro="$3" authorized="$4"
  if [[ "$authorized" == true ]]; then
    send "$executor" "setCaller(address,bool)" "$vault" true >/dev/null
  fi
  send "$vault" "setSwapExecutor(address,address)" "$executor" "$xmetro" >/dev/null
  expect "SwapExecutor.callers(vault)" "$(call "$executor" "callers(address)(bool)" "$vault")" "$authorized"
  expect "CommissionVault.swapExecutor" "$(call "$vault" "swapExecutor()(address)")" "$executor"
  expect "CommissionVault.xMetro" "$(call "$vault" "xMetro()(address)")" "$xmetro"
}

replace_shared_vault_executor() {
  local vault="$1" previous="$2" replacement="$3" current xmetro authorized
  current="$(call "$vault" "swapExecutor()(address)")"
  [[ "$(lower "$current")" == "$(lower "$previous")" ]] || return 0

  xmetro="$(call "$vault" "xMetro()(address)")"
  authorized="$(call "$previous" "callers(address)(bool)" "$vault")"
  bind_vault_executor "$vault" "$replacement" "$xmetro" "$authorized"
  if [[ "$authorized" == true ]]; then
    send "$previous" "setCaller(address,bool)" "$vault" false >/dev/null
    expect "retired SwapExecutor.callers(vault)" "$(call "$previous" "callers(address)(bool)" "$vault")" false
  fi
}
