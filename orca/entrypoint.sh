#!/usr/bin/env bash
set -Eeuo pipefail

main() {
  local common
  local -a args=("$@")

  common="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/../common/init.sh"
  [[ -f "$common" ]] || common=/usr/local/lib/container-common/init.sh
  # shellcheck source=../common/init.sh
  source "$common"
  common_prepare_user

  export PATH="$HOME/.local/bin:$PATH"
  export AGENT_CLIS="${AGENT_CLIS-none}"
  common_initialize

  # orca serve 默认发布回环配对地址；容器里用 ORCA_PAIRING_ADDRESS 注入实际可达地址。
  if [[ "${args[0]-}" == orca-ide && "${args[1]-}" == serve ]]; then
    local -a remaining=("${args[@]:2}") arg
    local have_address=false
    for arg in "${remaining[@]}"; do
      case "$arg" in
        --pairing-address | --pairing-address=*) have_address=true ;;
      esac
    done
    if [[ "$have_address" != true && -n "${ORCA_PAIRING_ADDRESS:-}" ]]; then
      args=("${args[0]}" "${args[1]}" --pairing-address "$ORCA_PAIRING_ADDRESS" "${remaining[@]}")
    fi
  fi

  exec "${args[@]}"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
