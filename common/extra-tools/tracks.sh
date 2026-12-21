#!/usr/bin/env bash

# 轨道：共享卷中的 <工具>/tracks/<名称>，是指向某个版本目录的相对链接，只由管理端维护。
#   latest           全部可用版本中最高的一个
#   1、1.27、1.27.5  该前缀下最高的可用版本；同一版本安装过多次时取最近一次
# 只读消费端把本容器的 current 链接到轨道。每次执行命令时内核都会重新解析整条链接，
# 管理端切换轨道后，消费端新启动的命令立即使用新版本，不需要重启容器。

# 去掉 go 前缀和构建号：go1.27.5 -> 1.27.5，21.0.5+11 -> 21.0.5。
extra_tools_numeric_version() {
  local version="${1#go}"
  printf '%s\n' "${version%%+*}"
}

# 消费端默认跟随的轨道层级：主版本升级可能不兼容，等容器重启再切换；
# Python 的扩展模块、pythonlib 和虚拟环境按次版本区分，次版本升级同样等重启。
extra_tools_track_depth() {
  case "$1" in python) printf '2\n' ;; *) printf '1\n' ;; esac
}

# 版本尚未安装时，按各安装器发布的命令生成入口；装好后重启容器会按实际目录重新生成。
extra_tools_pending_commands() {
  case "$1" in
    go) printf '%s\n' go gofmt ;;
    python) printf '%s\n' python python3 ;;
    rust) printf '%s\n' cargo rustc rustdoc ;;
    node) printf '%s\n' node npm npx ;;
    bun) printf '%s\n' bun bunx ;;
    java) printf '%s\n' java javac jar jshell ;;
    uv) printf '%s\n' uv uvx ;;
    dotnet | deno) printf '%s\n' "$1" ;;
  esac
}

# 管理端：按已完成且可运行的版本重算全部轨道，只改有变化的链接；调用方持有 .extra-tools.lock。
extra_tools_refresh_tracks() {
  local name tracks version directory part prefix track link
  local EXTRA_TOOLS_INTERNAL_REQUEST=latest
  local -a parts=() claims=()
  local -A wanted=() changed=()
  for name in go dotnet python rust node bun deno java uv; do
    tracks="$EXTRA_TOOLS_INTERNAL_ROOT/$name/tracks"
    wanted=() changed=()
    # 从新到旧依次认领尚无归属的轨道，只探测确实能认领轨道的版本。
    while IFS=$'\t' read -r version directory; do
      version="$(extra_tools_numeric_version "$version")"
      [[ "$version" =~ ^[0-9]+(\.[0-9]+)*$ ]] || continue
      IFS=. read -r -a parts <<<"$version"
      claims=() prefix=''
      [[ -n "${wanted[latest]+x}" ]] || claims+=(latest)
      for part in "${parts[@]}"; do
        prefix+="${prefix:+.}$part"
        [[ -n "${wanted[$prefix]+x}" ]] || claims+=("$prefix")
      done
      ((${#claims[@]})) || continue
      extra_tools_probe "$name" "$directory" >/dev/null 2>&1 || continue
      for track in "${claims[@]}"; do wanted[$track]="${directory##*/}"; done
    done < <(extra_tools_cached_releases "$name")
    while IFS= read -r track; do
      [[ -n "$track" ]] || continue
      [[ "$(readlink -- "$tracks/$track" 2>/dev/null || true)" != "../releases/${wanted[$track]}" ]] || continue
      mkdir -p -- "$tracks" || return
      extra_tools_activate "../releases/${wanted[$track]}" "$tracks/$track" || return
      changed[${wanted[$track]}]+="${changed[${wanted[$track]}]:+, }$track"
    done < <(printf '%s\n' "${!wanted[@]}" | sort -V)
    for directory in "${!changed[@]}"; do
      extra_tools_log "$name: tracks ${changed[$directory]} -> $directory"
    done
    for link in "$tracks"/*; do
      [[ -L "$link" && -z "${wanted[${link##*/}]+x}" ]] || continue
      rm -f -- "$link" || return
      extra_tools_log "$name: track ${link##*/} removed; no release left"
    done
    if [[ -d "$tracks" ]]; then rmdir --ignore-fail-on-non-empty -- "$tracks" || return; fi
  done
}

# 只读消费端：把 current 链接到轨道。请求的版本比默认层级更具体时跟随所请求的轨道，
# 否则跟随所选版本的主版本（Python 为次版本）；轨道缺失或指向其他版本（旧版管理端、
# 最新版本探测失败）时直接链接所选版本。尚未安装时先链接到将来的轨道，装好后即可使用。
extra_tools_use_track() {
  local name="$1" request="$2" version="$3" selected="$4" depth track link
  local current="$EXTRA_TOOLS_INTERNAL_PROFILE/$name/current"
  local -a parts=()
  if [[ -z "$selected" ]]; then
    track=latest
    if [[ "$request" =~ ^[0-9] ]]; then track="$request"; fi
    extra_tools_activate_release "$EXTRA_TOOLS_INTERNAL_ROOT/$name/tracks/$track" "$current" || return
    extra_tools_log "WARNING: $name@$request is not installed in shared $EXTRA_TOOLS_INTERNAL_ROOT yet; its commands start working once tool-manager installs it"
    return
  fi
  depth="$(extra_tools_track_depth "$name")"
  if [[ "$request" =~ ^[0-9] ]]; then IFS=. read -r -a parts <<<"$request"; fi
  if ((${#parts[@]} >= depth)); then
    track="$request"
  else
    IFS=. read -r -a parts <<<"$(extra_tools_numeric_version "$version")"
    track="$(IFS=.; printf '%s' "${parts[*]:0:depth}")"
  fi
  link="$EXTRA_TOOLS_INTERNAL_ROOT/$name/tracks/$track"
  if [[ -L "$link" && "$(readlink -f -- "$link")" == "$(readlink -f -- "$selected")" ]]; then
    extra_tools_activate_release "$link" "$current" || return
    extra_tools_log "$name: using shared $version, following tracks/$track"
  else
    extra_tools_activate_release "$selected" "$current" || return
    extra_tools_log "$name: using shared $version"
  fi
}
