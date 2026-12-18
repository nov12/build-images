#!/usr/bin/env bash

extra_tools_require_uv() {
  if [[ -x "$EXTRA_TOOLS_INTERNAL_PROFILE/uv/current/uv" ]]; then EXTRA_TOOLS_INTERNAL_UV="$EXTRA_TOOLS_INTERNAL_PROFILE/uv/current/uv"; fi
  [[ -z "$EXTRA_TOOLS_INTERNAL_UV" ]] || return 0
  extra_tools_update_tool uv latest || return
  EXTRA_TOOLS_INTERNAL_UV="$EXTRA_TOOLS_INTERNAL_PROFILE/uv/current/uv"
}

extra_tools_install_uv() {
  local request="$1" architecture triple asset metadata version url hash
  architecture="$(extra_tools_architecture)" || return
  case "$architecture" in x64) triple=x86_64-unknown-linux-gnu ;; arm64) triple=aarch64-unknown-linux-gnu ;; esac
  asset="uv-$triple.tar.gz"
  # 只有主/次版本范围需要 GitHub API 列出标签；最新版和完整版本直接使用发布页地址和校验文件。
  case "$request" in
    latest | stable) version="$(extra_tools_github_latest_tag astral-sh/uv)" || return ;;
    *.*.*) version="$request" ;;
    *)
      metadata="$(extra_tools_github_release astral-sh/uv "$request" '')" || return
      version="$(jq -er '.tag_name' <<<"$metadata")" || return ;;
  esac
  [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { extra_tools_log "uv: unexpected version $version"; return 1; }
  EXTRA_TOOLS_INTERNAL_VERSION="$version"
  extra_tools_try_existing uv "$version" && return 0
  url="https://github.com/astral-sh/uv/releases/download/$version/$asset"
  hash="$(extra_tools_fetch "$url.sha256")" || return
  hash="${hash%%[[:space:]]*}"
  extra_tools_install_archive uv "$version" "$url" "$hash" sha256 1
}
