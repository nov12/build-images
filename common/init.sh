#!/usr/bin/env bash

source "${BASH_SOURCE[0]%/*}/user.sh"

source "${BASH_SOURCE[0]%/*}/proxy.sh"

source "${BASH_SOURCE[0]%/*}/agent-cli.sh"

source "${BASH_SOURCE[0]%/*}/extra-tools.sh"

common_update_once() {
  case "$AGENT_CLI_MANAGER_SELECTED" in
    '' | none) return 0 ;;
  esac
  agent_cli_update_all || agent_cli_log "update cycle failed; continuing"
}

common_updates_enabled() {
  case "$AGENT_CLI_MANAGER_SELECTED" in
    '' | none) return 1 ;;
  esac
  [[ "${TOOLS_ROLE:-local}" != readonly ]] || return 1
  [[ "${CLI_INSTALL_MODE:-update}" != skip ]] || return 1
  [[ "${CLI_UPDATE_INTERVAL:-86400}" =~ ^[1-9][0-9]*$ ]]
}

common_update_loop() {
  local interval="${CLI_UPDATE_INTERVAL:-86400}"
  while common_updates_enabled; do
    sleep "$interval" || return
    common_update_once
  done
}

common_initialize() {
  [[ "${COMMON_INITIALIZED_PID:-}" == "$BASHPID" ]] && return 0
  common_proxy_environment
  common_prepare_user "" || return
  common_python_environment || return
  mkdir -p -- "$PYTHON_PACKAGES_ROOT" "$UV_ENVIRONMENTS_ROOT" || return
  agent_cli_initialize || return
  common_update_once
  if common_updates_enabled; then
    common_update_loop &
  fi
  extra_tools_initialize
  common_python_publish_uv || return
  PATH="$(extra_tools_profile_directory)/bin:$PATH"
  export PATH
  export PATH="$AGENT_CLI_MANAGER_ROOT/bin:$PATH"
  COMMON_INITIALIZED_PID="$BASHPID"
}

common_run_updates() {
  common_proxy_environment
  common_prepare_user "" || return
  common_python_environment || return
  mkdir -p -- "$PYTHON_PACKAGES_ROOT" "$UV_ENVIRONMENTS_ROOT" || return
  common_python_publish_uv || return
  agent_cli_initialize || return
  # 只读角色只生成本容器入口，没有更新任务。
  if [[ "${TOOLS_ROLE:-local}" == readonly ]]; then
    extra_tools_initialize
    common_python_publish_uv
    return
  fi
  common_update_once
  local tools_pid=''
  if extra_tools_enabled; then
    extra_tools_initialize &
    tools_pid="$!"
  fi
  common_update_loop
  if [[ -n "$tools_pid" ]]; then wait "$tools_pid"; fi
}
