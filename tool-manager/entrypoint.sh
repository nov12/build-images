#!/usr/bin/env bash
# 共享工具管理端：集中安装、更新、校验和清理共享卷中的 Agent CLI 与开发工具。
# 默认常驻并按周期更新；其他子命令执行完即退出。
set -Eeuo pipefail

usage() {
  cat <<'USAGE'
Usage: tool-manager [command] [options]

Commands:
  daemon                 Run update now, then every UPDATE_INTERVAL seconds (default 86400);
                         keeps running (default). Each successful round removes old versions,
                         keeping PRUNE_KEEP (default 2, 0 disables) per CLI and per minor
                         version of each tool; Python is never pruned automatically
  update                 Check AGENT_CLIS / EXTRA_TOOLS once and install newer versions
  install                Install missing AGENT_CLIS / EXTRA_TOOLS; reuse installed versions
  list                   List installed versions
  verify                 Check that entries and releases run and stay inside the shared volume
  prune [--keep N] [--dry-run] [name...]
                         Remove old versions, keeping N per CLI or tool (default 2).
                         Python is pruned only when named explicitly.
  help                   Show this help

Any other command runs as is, e.g. `tool-manager bash`.
USAGE
}

log() {
  printf '[tool-manager] %s\n' "$*" >&2
}

# 共享卷内容要能被其他 UID 的消费者读取。
umask 022

if [[ "${TOOLS_ROLE:-manage}" != manage ]]; then
  log "TOOLS_ROLE=$TOOLS_ROLE is ignored; tool-manager always uses the manage role"
fi
export TOOLS_ROLE=manage

# 数字用户没有系统家目录时，npm 日志和配置使用临时目录。
if [[ "${HOME:-/}" == / || ! -w "${HOME:-/}" ]]; then
  export HOME=/tmp/tool-manager
fi
mkdir -p -- "$HOME"

# shellcheck source=../common/init.sh
source /usr/local/lib/container-common/init.sh
common_proxy_environment
common_prepare_user ""
AGENT_CLI_ROOT="$(agent_cli_root)"
EXTRA_TOOLS_ROOT="$(extra_tools_root)"
export AGENT_CLI_ROOT EXTRA_TOOLS_ROOT

command="${1:-daemon}"
if (($#)); then shift; fi

require_volumes() {
  local root failed=0
  for root in "$AGENT_CLI_ROOT" "$EXTRA_TOOLS_ROOT"; do
    if [[ ! -d "$root" ]]; then
      log "$root does not exist; mount the shared volume there"
      failed=1
    elif [[ "$1" == write && ! -w "$root" ]]; then
      log "$root is not writable by $(id -u):$(id -g); mount it read-write and chown it to PUID:PGID"
      failed=1
    fi
  done
  return "$failed"
}

# 其他 UID 的消费者需要读取全部内容；隐藏的锁、临时目录和 uv 下载缓存除外。
check_permissions() {
  local root path
  for root in "$AGENT_CLI_ROOT" "$EXTRA_TOOLS_ROOT"; do
    path="$(find "$root" -mindepth 1 \( -path "$root/.*" -o -path "$root/cache" \) -prune -o \
      \( -type d ! -perm -o=rx -o -type f ! -perm -o=r \) -print -quit 2>/dev/null || true)"
    [[ -z "$path" ]] || log "warning: $path is not readable by other users; consumers with another UID cannot use it (chmod -R a+rX $root)"
  done
}

run_verify() {
  local status=0
  agent_cli_initialize || return
  agent_cli_verify || status=1
  extra_tools_verify "$EXTRA_TOOLS_ROOT" || status=1
  check_permissions
  if ((status == 0)); then log 'verify: ok'; else log 'verify: failed'; fi
  return "$status"
}

run_install() {
  require_volumes write || return
  if [[ "$1" == install ]]; then
    export CLI_INSTALL_MODE=skip TOOLS_INSTALL_MODE=skip
  else
    # 每次 update 都重新检查，不受上次检查时间影响。
    rm -f -- "$(extra_tools_profile_directory)/extra-tools-state.json"
  fi
  agent_cli_initialize || return
  agent_cli_update_all || log 'Agent CLI update failed; continuing'
  extra_tools_install "$EXTRA_TOOLS_ROOT" || log 'Tool installation failed; continuing'
  run_verify
}

# 常驻模式每轮更新后的自动清理，在 run_install 之后的同一子 shell 中调用。
# CLI 入口由全部消费端共用，按 CLI 保留 keep 个；开发工具可能被消费端固定在某个次版本，
# 管理端看不到，因此按次版本各保留 keep 个，不会移除任何主、次版本轨道。
run_auto_prune() {
  local keep="$1"
  ((keep > 0)) || return 0
  agent_cli_prune "$keep" 0 || log 'automatic Agent CLI prune failed; continuing'
  EXTRA_TOOLS_PRUNE_SCOPE=minor extra_tools_prune "$EXTRA_TOOLS_ROOT" "$keep" 0 ||
    log 'automatic tool prune failed; continuing'
}

# 常驻模式：启动时更新一轮，之后每隔 UPDATE_INTERVAL 秒再更新；单轮失败只记录，不退出。
run_daemon() {
  local interval="${UPDATE_INTERVAL:-86400}" keep="${PRUNE_KEEP:-2}" next
  if [[ ! "$interval" =~ ^[1-9][0-9]{0,8}$ ]]; then
    log "UPDATE_INTERVAL must be a positive number of seconds (got '$interval'); for a single run use the update command"
    return 64
  fi
  if [[ ! "$keep" =~ ^(0|[1-9][0-9]{0,3})$ ]]; then
    log "PRUNE_KEEP must be the number of versions to keep, or 0 to disable automatic pruning (got '$keep')"
    return 64
  fi
  require_volumes write || return
  log "daemon: updating now and every ${interval}s"
  while :; do
    # 每轮在后台子 shell 中运行：PATH 等初始化状态不跨轮累积，set -e 照常生效，
    # 等待期间也能及时响应停止信号。校验失败时 set -e 直接结束本轮，保留全部旧版本。
    ( run_install update; run_auto_prune "$keep" ) &
    wait "$!" || log 'update cycle failed; will retry at the next interval'
    next="$(date -d "@$(($(date +%s) + interval))" '+%F %T %Z' 2>/dev/null || true)"
    log "next update in ${interval}s${next:+ ($next)}"
    sleep "$interval" &
    wait "$!"
  done
}

run_prune() {
  local keep=2 dry_run=0 name
  local -a clis=() tools=()
  while (($#)); do
    case "$1" in
      --keep)
        (($# >= 2)) || { log '--keep needs a value'; return 64; }
        keep="$2"
        shift ;;
      --keep=*) keep="${1#*=}" ;;
      -n | --dry-run) dry_run=1 ;;
      -*) log "Unknown option: $1"; return 64 ;;
      *)
        name="${1,,}"
        if [[ ",$AGENT_CLI_ALL," == *",$name,"* ]]; then
          clis+=("$name")
        elif extra_tools_supported "$name"; then
          tools+=("$name")
        else
          log "Unknown CLI or tool: $1"
          return 64
        fi ;;
    esac
    shift
  done
  require_volumes write || return
  AGENT_CLIS=none agent_cli_initialize || return
  # 指定名称时只清理所列项目；未指定时清理全部 CLI 和除 python 外的全部工具。
  if ((${#clis[@]} || ${#tools[@]} == 0)); then
    agent_cli_prune "$keep" "$dry_run" "${clis[@]}" || return
  fi
  if ((${#tools[@]} || ${#clis[@]} == 0)); then
    extra_tools_prune "$EXTRA_TOOLS_ROOT" "$keep" "$dry_run" "${tools[@]}" || return
  fi
}

case "$command" in
  daemon) run_daemon ;;
  install | update) run_install "$command" ;;
  list)
    require_volumes read
    AGENT_CLIS=none agent_cli_initialize
    printf 'Agent CLIs (%s)\n' "$AGENT_CLI_ROOT"
    agent_cli_list
    printf '\nExtra tools (%s)\n' "$EXTRA_TOOLS_ROOT"
    extra_tools_list "$EXTRA_TOOLS_ROOT" ;;
  verify) require_volumes read && run_verify ;;
  prune) run_prune "$@" ;;
  help | -h | --help) usage ;;
  *) exec "$command" "$@" ;;
esac
