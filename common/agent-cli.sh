#!/usr/bin/env bash

source "${BASH_SOURCE[0]%/*}/extra-tools/paths.sh"

AGENT_CLI_ALL='codex,claude,opencode,gemini,qwen,kimi,copilot,pi,cline,amp,agy,grok,cursor-agent,omp,dsh,droid,codebuddy,crush,goose'

agent_cli_log() {
  printf '[agent-update] %s\n' "$*"
}

# 判断由本脚本管理的 Agent CLI 是否正在运行
agent_cli_is_running() {
  local name="$1" proc cmd exe profile_bin

  # 管理端看不到消费容器的进程；入口原子切换，旧版本由 prune 按保留数量清理。
  [[ "${TOOLS_ROLE:-local}" != manage ]] || return 1
  profile_bin="$(agent_cli_profile_directory)/bin" || return

  for proc in /proc/[0-9]*; do
    [[ -r "$proc/cmdline" ]] || continue
    [[ "${proc##*/}" == "$BASHPID" ]] && continue

    cmd="$(tr '\0' ' ' <"$proc/cmdline" 2>/dev/null || true)"
    exe="$(readlink "$proc/exe" 2>/dev/null || true)"

    if [[ "$cmd" == *"$AGENT_CLI_MANAGER_ROOT/releases/$name/"* ||
      "$cmd" == *"$AGENT_CLI_MANAGER_ROOT/releases/$name-"* ||
      "$cmd" == *"$AGENT_CLI_MANAGER_ROOT/bin/$name "* ||
      "$cmd" == *"$profile_bin/$name "* ||
      "$cmd" == "$name "* ||
      "$exe" == "$AGENT_CLI_MANAGER_ROOT/releases/$name-"* ||
      "$exe" == "$AGENT_CLI_MANAGER_ROOT/releases/$name/"* ]]; then
      return 0
    fi
  done

  return 1
}

# 仅在 Agent 未运行时清理旧版本
agent_cli_prune_old() {
  local name="$1" keep="$2"

  [[ "${TOOLS_ROLE:-local}" != manage ]] || return 0
  agent_cli_is_running "$name" && return 0

  find "$AGENT_CLI_MANAGER_ROOT/releases/$name" \
    -mindepth 1 -maxdepth 1 -type d \
    ! -name "$keep" \
    -exec rm -rf -- {} +

  find "$AGENT_CLI_MANAGER_ROOT/releases" \
    -mindepth 1 -maxdepth 1 -type d \
    -name "${name}-*" \
    -exec rm -rf -- {} +
}

agent_cli_activate_entry() {
  local name="$1" target="$2" temporary
  temporary="$(mktemp -d "$AGENT_CLI_MANAGER_ROOT/bin/.$name.XXXXXXXX")" || return 1
  if ! ln -s -- "$target" "$temporary/$name" || ! mv -Tf -- "$temporary/$name" "$AGENT_CLI_MANAGER_ROOT/bin/$name"; then
    rm -rf -- "$temporary"
    return 1
  fi
  rm -rf -- "$temporary"
}

agent_cli_version_matches() {
  local version="$1" request="$2"
  case "$request" in
    latest | stable) return 0 ;;
    *.*.*) [[ "$version" == "$request" ]] ;;
    *) [[ "$version" == "$request."* && "$version" != *-* ]] ;;
  esac
}

agent_cli_reuse_existing() {
  local name="$1" wanted="${2:-}" request="${3:-latest}" binary output version highest
  while IFS= read -r binary; do
    [[ -x "$binary" ]] || continue
    if [[ "${TOOLS_ROLE:-local}" == manage || " goose grok dsh " == *" $name "* ]]; then
      # 共享入口只能指向共享卷内的安装，镜像自带的同名命令在其他容器中不存在；
      # 以下名称与常见工具重名，也不采纳系统中的同名命令：goose（pressly/goose 数据库迁移）、
      # grok（正则匹配工具）、dsh（Debian 的 Dancer's shell）。
      common_path_within "$(readlink -f -- "$binary")" "$AGENT_CLI_MANAGER_ROOT" || continue
    fi
    output="$(PATH="$AGENT_CLI_MANAGER_PATH" timeout 15s "$binary" --version 2>&1)" || continue
    version=unknown
    if [[ "$output" =~ ([0-9]+\.[0-9]+\.[0-9]+([+-][0-9A-Za-z.-]+)?) ]]; then version="${BASH_REMATCH[1]}"; fi
    agent_cli_version_matches "$version" "$request" || continue
    if [[ -n "$wanted" ]]; then
      [[ "$version" != unknown ]] || continue
      if [[ "$version" != "$wanted" && "$version" == *-* ]]; then continue; fi
      highest="$(printf '%s\n%s\n' "$version" "$wanted" | sort -V | tail -n 1)"
      [[ "$highest" == "$version" ]] || continue
    fi
    if [[ "$binary" != "$AGENT_CLI_MANAGER_ROOT/bin/$name" ]]; then
      if agent_cli_is_running "$name"; then
        agent_cli_log "$name: running; activation postponed"
        return 0
      fi
      [[ "$binary" == /* ]] || binary="$PWD/$binary"
      agent_cli_activate_entry "$name" "$binary" || return
    fi
    agent_cli_log "$name: reusing existing installation ($version)"
    return 0
  done < <(
    printf '%s\n' "$AGENT_CLI_MANAGER_ROOT/bin/$name"
    type -aP "$name" 2>/dev/null || true
  )
  return 1
}

# 检查并按需更新一个 CLI
agent_cli_update_one() {
  local name="$1" package="$2" request="${3:-latest}"
  local latest wanted dest legacy stage mode="${CLI_INSTALL_MODE:-update}"

  if [[ "$request" =~ ^[0-9]+\.[0-9]+\.[0-9]+([+-][0-9A-Za-z.-]+)?$ ]]; then
    latest="$request"
    if [[ "$mode" != overwrite ]] && agent_cli_reuse_existing "$name" "$latest" "$request"; then return 0; fi
  else
    if [[ "$mode" == skip ]] && agent_cli_reuse_existing "$name" '' "$request"; then return 0; fi
    latest="$(PATH="$AGENT_CLI_MANAGER_PATH" timeout 20s "$AGENT_CLI_MANAGER_NODE" "$AGENT_CLI_MANAGER_NPM" view "$package@$request" version --json \
    --no-update-notifier \
    --cache "$AGENT_CLI_MANAGER_CACHE" \
    --fetch-retries=0 \
    --fetch-timeout=12000 2>/dev/null | "$AGENT_CLI_MANAGER_NODE" -e '
const metadata = JSON.parse(require("node:fs").readFileSync(0, "utf8"));
const versions = Array.isArray(metadata) ? metadata : [metadata];
for (const version of versions) {
  if (typeof version === "string" && /^[0-9]+\.[0-9]+\.[0-9]+([+-][0-9A-Za-z.-]+)?$/.test(version)) console.log(version);
}
' 2>/dev/null | sort -V | tail -n 1 || true)"
  fi

  if [[ ! "$latest" =~ ^[0-9]+\.[0-9]+\.[0-9]+([+-][0-9A-Za-z.-]+)?$ ]]; then
    agent_cli_log "$name: version check failed; skipping"
    return 0
  fi

  if [[ "$mode" != overwrite && "$request" != "$latest" ]] && agent_cli_reuse_existing "$name" "$latest" "$request"; then return 0; fi

  dest="$AGENT_CLI_MANAGER_ROOT/releases/$name/$latest"
  legacy="$AGENT_CLI_MANAGER_ROOT/releases/${name}-${latest}"
  wanted="../releases/$name/$latest/node_modules/.bin/$name"

  # 运行中的 Agent 不执行升级
  if agent_cli_is_running "$name"; then
    agent_cli_log "$name: running; update postponed"
    return 0
  fi

  mkdir -p "$AGENT_CLI_MANAGER_ROOT/bin" "$AGENT_CLI_MANAGER_ROOT/releases/$name" || return 1

  if [[ "$mode" != overwrite && ! -e "$dest" ]] && timeout 15s "$legacy/node_modules/.bin/$name" \
    --version >/dev/null 2>&1; then
    mv -- "$legacy" "$dest" || return 1
  fi

  if [[ "$mode" == overwrite ]] || ! timeout 15s "$dest/node_modules/.bin/$name" \
    --version >/dev/null 2>&1; then
    stage="$(mktemp -d "$AGENT_CLI_MANAGER_ROOT/releases/$name/.stage.XXXXXXXX")" || return 1
    common_shared_directory_mode "$stage" || { rm -rf -- "$stage"; return 1; }

    # 为当前 CLI 创建独立 npm 项目，允许必要的安装脚本
    if ! NODE_STAGE="$stage" NODE_PKG="$package" "$AGENT_CLI_MANAGER_NODE" <<'NODE'
const fs = require('node:fs');
const path = require('node:path');
const packageName = process.env.NODE_PKG;
const dependencyScripts = {
  // protobufjs only checks the parent manifest's version range.
  '@earendil-works/pi-coding-agent': { protobufjs: false },
  cline: { protobufjs: false },
  // These dependencies install native bindings used by their CLIs.
  '@google/gemini-cli': { '@github/keytar': true, 'node-pty': true },
  '@deepseek-ai/dsh': { protobufjs: false, 'node-pty': true },
  '@qwen-code/qwen-code': { '@qwen-code/audio-capture': true },
};

fs.writeFileSync(
  path.join(process.env.NODE_STAGE, 'package.json'),
  JSON.stringify({
    name: 'agent-cli-runtime',
    version: '1.0.0',
    private: true,
    allowScripts: {
      [packageName]: true,
      ...dependencyScripts[packageName],
    },
  })
);
NODE
    then
      agent_cli_log "$name: setup failed; keeping old version"
      rm -rf -- "$stage"
      return 1
    fi

    agent_cli_log "$name: installing $latest"

    # 本地安装，避免全局 prefix/lib 路径问题
    if ! PATH="$AGENT_CLI_MANAGER_PATH" timeout 300s "$AGENT_CLI_MANAGER_NODE" "$AGENT_CLI_MANAGER_NPM" install \
      --prefix "$stage" \
      --no-save \
      --no-package-lock \
      --include=optional \
      --no-audit --no-fund --no-update-notifier \
      --foreground-scripts \
      --fetch-retries=0 \
      --fetch-timeout=20000 \
      --cache "$AGENT_CLI_MANAGER_CACHE" \
      "$package@$latest"; then

      agent_cli_log "$name: installation failed; keeping old version"
      rm -rf -- "$stage"
      return 0
    fi

    # 验证新版本能够实际运行
    if ! timeout 15s "$stage/node_modules/.bin/$name" \
      --version >/dev/null 2>&1; then

      agent_cli_log "$name: validation failed; keeping old version"
      rm -rf -- "$stage"
      return 0
    fi

    # 避免安装期间 Agent 被启动
    if agent_cli_is_running "$name"; then
      agent_cli_log "$name: running; activation postponed"
      rm -rf -- "$stage"
      return 0
    fi

    if [[ -e "$dest" ]]; then dest+=".${stage##*.}"; fi
    if ! mv -- "$stage" "$dest"; then
      agent_cli_log "$name: release activation failed"
      rm -rf -- "$stage"
      return 1
    fi
    wanted="../releases/$name/${dest##*/}/node_modules/.bin/$name"
  fi

  if agent_cli_is_running "$name"; then
    agent_cli_log "$name: running; activation postponed"
    return 0
  fi

  # 原子切换可执行入口
  if ! agent_cli_activate_entry "$name" "$wanted"; then
    agent_cli_log "$name: entry activation failed; keeping current entry"
    return 1
  fi

  agent_cli_log "$name: ready ($latest)"

  # 只保留一个正式版本
  agent_cli_prune_old "$name" "${dest##*/}"

  # 清理旧脚本留下的全局 npm 安装
  if [[ "${TOOLS_ROLE:-local}" != manage ]] && ! agent_cli_is_running "$name"; then
    rm -rf -- "$AGENT_CLI_MANAGER_ROOT/lib/node_modules/$package"
  fi
}

agent_cli_update_agy() {
  local binary="$AGENT_CLI_MANAGER_ROOT/bin/agy"
  local installer stage mode="${CLI_INSTALL_MODE:-update}" resolved

  if [[ "$mode" == skip ]] && agent_cli_reuse_existing agy; then return 0; fi

  if agent_cli_is_running agy; then
    agent_cli_log "agy: busy, update postponed"
    return 0
  fi

  resolved="$(readlink -f -- "$binary" 2>/dev/null || true)"
  if [[ "$mode" == overwrite || ! -x "$binary" || "$resolved" != "$AGENT_CLI_MANAGER_ROOT/"* ]]; then
    agent_cli_log "agy: installing"
    installer="$(mktemp)" || return 1
    mkdir -p "$AGENT_CLI_MANAGER_ROOT/releases/agy" || { rm -f -- "$installer"; return 1; }
    stage="$(mktemp -d "$AGENT_CLI_MANAGER_ROOT/releases/agy/install.XXXXXXXX")" || { rm -f -- "$installer"; return 1; }
    common_shared_directory_mode "$stage" || { rm -f -- "$installer"; rm -rf -- "$stage"; return 1; }

    if curl -fsSL --retry 2 --max-time 90 \
      https://antigravity.google/cli/install.sh \
      -o "$installer" &&
      NPM_CONFIG_CACHE="$AGENT_CLI_MANAGER_CACHE" timeout 300s bash "$installer" --dir "$stage" &&
      timeout 15s "$stage/agy" --version >/dev/null 2>&1; then
      if ! agent_cli_is_running agy && agent_cli_activate_entry agy "$stage/agy"; then
        agent_cli_prune_old agy "${stage##*/}"
        stage=''
      fi
    else
      agent_cli_log "agy: installation failed; keeping old version"
    fi

    rm -f -- "$installer"
    if [[ -n "$stage" ]]; then rm -rf -- "$stage"; fi
  else
    timeout 120s "$binary" update || agent_cli_log "agy: update check failed"
  fi
}

# 发布页跳转解析 GitHub 最新标签（去掉前缀 v），避开 GitHub API 匿名限流。
agent_cli_github_latest_version() {
  local location
  location="$(curl -fsSI --proto '=https' --retry 2 --connect-timeout 15 --max-time 45 \
    -o /dev/null -w '%{redirect_url}' "https://github.com/$1/releases/latest")" || return 1
  [[ "$location" =~ /releases/tag/v?([0-9]+\.[0-9]+\.[0-9]+)$ ]] || return 1
  printf '%s\n' "${BASH_REMATCH[1]}"
}

# 以官方发布包或单文件程序分发的 CLI：输出“版本<TAB>下载地址<TAB>格式<TAB>SHA256SUMS 地址（可为空）”。
# 格式：tar:N 为 tar.gz（解压时去掉 N 层目录），gzip 为 gzip 压缩的单个程序，raw 为未压缩的单个程序。
# 只支持最新版和完整版本：这些发布渠道没有可供按主/次版本筛选的索引。
agent_cli_archive_source() {
  local name="$1" request="$2" arch triple version page base
  case "$(uname -m)" in
    x86_64 | amd64) arch=x64 triple=x86_64 ;;
    aarch64 | arm64) arch=arm64 triple=aarch64 ;;
    *) return 1 ;;
  esac
  version="$request"
  case "$name" in
    cursor-agent)
      if [[ "$request" == latest ]]; then
        # 官方安装器（cursor.com/install）内嵌当前版本的下载地址。
        page="$(curl -fsSL --proto '=https' --retry 2 --connect-timeout 15 --max-time 45 https://cursor.com/install)" || return 1
        [[ "$page" =~ downloads\.cursor\.com/lab/([0-9]+\.[0-9]+\.[0-9]+-[0-9A-Za-z]+)/ ]] || return 1
        version="${BASH_REMATCH[1]}"
      fi
      printf '%s\t%s\t%s\t\n' "$version" "https://downloads.cursor.com/lab/$version/linux/$arch/agent-cli-package.tar.gz" tar:1 ;;
    goose)
      if [[ "$request" == latest ]]; then version="$(agent_cli_github_latest_version aaif-goose/goose)" || return 1; fi
      printf '%s\t%s\t%s\t\n' "$version" "https://github.com/aaif-goose/goose/releases/download/v$version/goose-$triple-unknown-linux-gnu.tar.gz" tar:0 ;;
    grok)
      # 与官方安装器（x.ai/cli/install.sh）相同：stable 频道指针给出版本，x.ai 不可达时改用 GCS 源。
      base=https://x.ai/cli
      if [[ "$request" == latest ]]; then
        if ! version="$(curl -fsSL --proto '=https' --retry 2 --connect-timeout 15 --max-time 45 "$base/stable")"; then
          base=https://storage.googleapis.com/grok-build-public-artifacts/cli
          version="$(curl -fsSL --proto '=https' --retry 2 --connect-timeout 15 --max-time 45 "$base/stable")" || return 1
        fi
        version="${version//[[:space:]]/}"
        [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z._]+)?$ ]] || return 1
      fi
      printf '%s\t%s\t%s\t\n' "$version" "$base/grok-$version-linux-$triple.gz" gzip ;;
    omp)
      if [[ "$request" == latest ]]; then version="$(agent_cli_github_latest_version can1357/oh-my-pi)" || return 1; fi
      base="https://github.com/can1357/oh-my-pi/releases/download/v$version"
      printf '%s\t%s\t%s\t%s\n' "$version" "$base/omp-linux-$arch" raw "$base/SHA256SUMS.txt" ;;
    *) return 1 ;;
  esac
}

# 按发布方的 SHA256SUMS 校验下载的文件。
agent_cli_check_sha256() {
  local file="$1" sums_url="$2" asset="$3" sums expected actual
  sums="$(curl -fsSL --proto '=https' --retry 2 --connect-timeout 15 --max-time 60 "$sums_url")" || return 1
  expected="$(awk -v asset="$asset" '$2 == asset || $2 == "*" asset { print $1; exit }' <<<"$sums")"
  [[ "$expected" =~ ^[0-9a-f]{64}$ ]] || return 1
  actual="$(sha256sum -- "$file")" || return 1
  [[ "${actual%%[[:space:]]*}" == "$expected" ]]
}

# 下载官方发布包，安装到 releases/<name>/<version>，入口指向其中的同名可执行文件。
agent_cli_update_archive() {
  local name="$1" request="$2" metadata version url layout sums download dest stage wanted mode="${CLI_INSTALL_MODE:-update}"

  if [[ "$request" != latest ]]; then
    if [[ "$mode" != overwrite ]] && agent_cli_reuse_existing "$name" "$request" "$request"; then return 0; fi
  elif [[ "$mode" == skip ]] && agent_cli_reuse_existing "$name" '' latest; then
    return 0
  fi

  if ! metadata="$(agent_cli_archive_source "$name" "$request")"; then
    agent_cli_log "$name: version check failed; skipping"
    return 0
  fi
  IFS=$'\t' read -r version url layout sums <<<"$metadata"

  if [[ "$mode" != overwrite && "$request" == latest ]] && agent_cli_reuse_existing "$name" "$version" latest; then return 0; fi

  dest="$AGENT_CLI_MANAGER_ROOT/releases/$name/$version"
  wanted="../releases/$name/$version/$name"

  if agent_cli_is_running "$name"; then
    agent_cli_log "$name: running; update postponed"
    return 0
  fi

  mkdir -p "$AGENT_CLI_MANAGER_ROOT/bin" "$AGENT_CLI_MANAGER_ROOT/releases/$name" || return 1

  if [[ "$mode" == overwrite ]] || ! timeout 30s "$dest/$name" --version >/dev/null 2>&1; then
    stage="$(mktemp -d "$AGENT_CLI_MANAGER_ROOT/releases/$name/.stage.XXXXXXXX")" || return 1
    common_shared_directory_mode "$stage" || { rm -rf -- "$stage"; return 1; }

    agent_cli_log "$name: installing $version"

    # 发布包有数百 MB，下载到安装目录所在的卷，不占用可能受限的 /tmp。
    download="$stage/.download"
    if ! curl -fsSL --proto '=https' --retry 2 --connect-timeout 15 --max-time 900 -o "$download" "$url"; then
      agent_cli_log "$name: download failed; keeping old version"
      rm -rf -- "$stage"
      return 0
    fi
    if [[ -n "$sums" ]] && ! agent_cli_check_sha256 "$download" "$sums" "${url##*/}"; then
      agent_cli_log "$name: checksum verification failed; keeping old version"
      rm -rf -- "$stage"
      return 0
    fi
    case "$layout" in
      tar:*) tar -xzf "$download" -C "$stage" --no-same-owner --strip-components="${layout#tar:}" ;;
      gzip) gzip -dc -- "$download" >"$stage/$name" && chmod 755 -- "$stage/$name" ;;
      raw) mv -- "$download" "$stage/$name" && chmod 755 -- "$stage/$name" ;;
      *) false ;;
    esac || {
      agent_cli_log "$name: installation failed; keeping old version"
      rm -rf -- "$stage"
      return 0
    }
    rm -f -- "$download"

    # 验证新版本能够实际运行
    if ! timeout 30s "$stage/$name" --version >/dev/null 2>&1; then
      agent_cli_log "$name: validation failed; keeping old version"
      rm -rf -- "$stage"
      return 0
    fi

    if agent_cli_is_running "$name"; then
      agent_cli_log "$name: running; activation postponed"
      rm -rf -- "$stage"
      return 0
    fi

    if [[ -e "$dest" ]]; then dest+=".${stage##*.}"; fi
    if ! mv -- "$stage" "$dest"; then
      agent_cli_log "$name: release activation failed"
      rm -rf -- "$stage"
      return 1
    fi
    wanted="../releases/$name/${dest##*/}/$name"
  fi

  if agent_cli_is_running "$name"; then
    agent_cli_log "$name: running; activation postponed"
    return 0
  fi

  if ! agent_cli_activate_entry "$name" "$wanted"; then
    agent_cli_log "$name: entry activation failed; keeping current entry"
    return 1
  fi

  agent_cli_log "$name: ready ($version)"
  agent_cli_prune_old "$name" "${dest##*/}"
}

agent_cli_update_agent() {
  local specification="$1" name request=latest package
  name="${specification%%@*}"
  if [[ "$specification" == *@* ]]; then request="${specification#*@}"; fi
  if [[ "$request" == stable ]]; then request=latest; fi
  if [[ "$request" != latest && ! "$request" =~ ^[0-9]+(\.[0-9]+){0,2}$ &&
    ! "$request" =~ ^[0-9]+\.[0-9]+\.[0-9]+([+-][0-9A-Za-z.-]+)?$ ]]; then
    agent_cli_log "$specification: unsupported version; skipping"
    return 0
  fi
  case "$name" in
    codex) package='@openai/codex' ;;
    claude) package='@anthropic-ai/claude-code' ;;
    opencode) package='@opencode/cli' ;;
    gemini) package='@google/gemini-cli' ;;
    qwen) package='@qwen-code/qwen-code' ;;
    kimi) package='@moonshot-ai/kimi-code' ;;
    copilot) package='@github/copilot' ;;
    pi) package='@earendil-works/pi-coding-agent' ;;
    cline) package='cline' ;;
    amp) package='@ampcode/cli' ;;
    dsh) package='@deepseek-ai/dsh' ;;
    droid) package='@factory/cli' ;;
    codebuddy) package='@tencent-ai/codebuddy-code' ;;
    crush) package='@charmland/crush' ;;
    grok | cursor-agent | omp | goose)
      if [[ "$request" != latest && ! "$request" =~ ^[0-9]+\.[0-9]+\.[0-9]+([+-][0-9A-Za-z.-]+)?$ ]]; then
        agent_cli_log "$name: only latest or a full version is supported; skipping"
        return 0
      fi
      agent_cli_update_archive "$name" "$request"
      return ;;
    agy)
      if [[ "$request" != latest ]]; then
        agent_cli_log 'agy: version selection is not supported; skipping'
        return 0
      fi
      agent_cli_update_agy
      return ;;
    *) agent_cli_log "$name: unsupported, skipping"; return 0 ;;
  esac
  agent_cli_update_one "$name" "$package" "$request"
}

# 按环境变量安装、检查和更新选中的 CLI
agent_cli_update_all() {
  [[ "${TOOLS_ROLE:-local}" != readonly ]] || return 0
  mkdir -p "$AGENT_CLI_MANAGER_ROOT/bin" "$AGENT_CLI_MANAGER_ROOT/releases" || {
    agent_cli_log "CLI directory is not writable"
    return 1
  }

  local selected="$AGENT_CLI_MANAGER_SELECTED"
  local agent name fd AGENT_CLI_MANAGER_CACHE
  local -a agents=()
  local -A seen=()

  case "$selected" in
    all)
      selected="$AGENT_CLI_ALL"
      ;;
    none)
      selected=""
      ;;
  esac

  [[ -z "$selected" ]] && return 0

  if ! exec {fd}>"$AGENT_CLI_MANAGER_ROOT/.update.lock"; then
    agent_cli_log "CLI update lock is not writable"
    return 1
  fi

  if ! flock -n "$fd"; then
    exec {fd}>&-
    agent_cli_log "Another update is running"
    return 0
  fi

  if ! AGENT_CLI_MANAGER_CACHE="$(mktemp -d "${TMPDIR:-/tmp}/agent-cli-cache.XXXXXXXX")"; then
    exec {fd}>&-
    return 1
  fi

  IFS=',' read -r -a agents <<<"$selected"

  for agent in "${agents[@]}"; do
    name="${agent%%@*}"
    [[ -z "$name" || -n "${seen[$name]+x}" ]] && continue
    seen[$name]=1

    agent_cli_update_agent "$agent" || agent_cli_log "$agent: update failed; continuing"
  done

  # 清理临时 npm 缓存
  rm -rf -- "$AGENT_CLI_MANAGER_CACHE" || true
  exec {fd}>&-
}

# 发布到本容器可写的 /tmp，不修改只读共享卷，也不枚举 CLI 名称。
agent_cli_publish_path() {
  local profile temporary
  profile="$(agent_cli_profile_directory)" || return
  if common_path_within "$AGENT_CLI_MANAGER_ROOT" "$profile"; then
    agent_cli_log "ERROR: AGENT_CLI_ROOT must not use the internal CLI entry directory: $profile" >&2
    return 1
  fi
  if [[ -L "$profile" ]] || ! (umask 077; mkdir -p -- "$profile") ||
    [[ ! -O "$profile" ]] || ! chmod 700 -- "$profile"; then
    agent_cli_log "ERROR: cannot prepare private CLI entry directory: $profile" >&2
    return 1
  fi
  temporary="$(mktemp -d "$profile/.path.XXXXXXXX")" || return
  if ! ln -s -- "$AGENT_CLI_MANAGER_ROOT/bin" "$temporary/bin" ||
    ! mv -Tf -- "$temporary/bin" "$profile/bin"; then
    rm -rf -- "$temporary"
    return 1
  fi
  rmdir -- "$temporary"
}

agent_cli_initialize() {
  local tools_root tools_bin profile_bin cli_profile packages_bin path_entry
  local -a path_entries=()
  tools_role >/dev/null || return
  tools_root="$(extra_tools_root)" || return
  tools_bin="$(realpath -m -- "$tools_root/bin")" || return
  profile_bin="$(extra_tools_profile_directory)" || return
  profile_bin="$(realpath -m -- "$profile_bin/bin")" || return
  packages_bin="$(python_packages_root)/bin" || return
  cli_profile="$(agent_cli_profile_directory)" || return
  IFS=: read -r -a path_entries <<<"$PATH"
  AGENT_CLI_MANAGER_PATH=''
  for path_entry in "${path_entries[@]}"; do
    case "${path_entry%/}" in "$tools_bin" | "$profile_bin" | "$packages_bin" | "$cli_profile/bin") continue ;; esac
    AGENT_CLI_MANAGER_PATH+="${AGENT_CLI_MANAGER_PATH:+:}${path_entry:-.}"
  done
  AGENT_CLI_MANAGER_NODE="$(PATH="$AGENT_CLI_MANAGER_PATH" type -P node || true)"
  AGENT_CLI_MANAGER_NPM="$(PATH="$AGENT_CLI_MANAGER_PATH" type -P npm || true)"
  AGENT_CLI_MANAGER_PATH="$(dirname -- "$AGENT_CLI_MANAGER_NODE"):$AGENT_CLI_MANAGER_PATH"
  AGENT_CLI_MANAGER_ROOT="$(agent_cli_root)" || return
  export AGENT_CLI_ROOT="$AGENT_CLI_MANAGER_ROOT"
  AGENT_CLI_MANAGER_SELECTED="${AGENT_CLIS-codex,claude,opencode}"
  AGENT_CLI_MANAGER_SELECTED="${AGENT_CLI_MANAGER_SELECTED//[[:space:]]/}"
  # 只为静态 PATH 已接入固定入口的镜像发布，其他 common 消费者保持原行为。
  if [[ ":$PATH:" == *":$cli_profile/bin:"* ]]; then
    agent_cli_publish_path || return
  fi
  export PATH="$AGENT_CLI_MANAGER_ROOT/bin:$PATH"

  if [[ "${TOOLS_ROLE:-local}" == readonly ]]; then
    agent_cli_check_shared
    return 0
  fi

  case "$AGENT_CLI_MANAGER_SELECTED" in
    '' | none) return 0 ;;
  esac

  case "${CLI_INSTALL_MODE:-update}" in
    skip | update | overwrite) ;;
    *) agent_cli_log 'CLI_INSTALL_MODE must be skip, update or overwrite'; return 1 ;;
  esac

  if ! mkdir -p "$AGENT_CLI_MANAGER_ROOT/bin" "$AGENT_CLI_MANAGER_ROOT/releases" 2>/dev/null; then
    echo "[agent-update] ERROR: $AGENT_CLI_MANAGER_ROOT is not writable by $(id -u):$(id -g)" >&2
    return 1
  fi

}

# 输出所选 CLI 规格（name 或 name@version），每行一个；all 展开为全部支持的 CLI。
agent_cli_selected_specifications() {
  local selected="$AGENT_CLI_MANAGER_SELECTED" specification
  local -a specifications=()
  local -A seen=()
  case "$selected" in
    all) selected="$AGENT_CLI_ALL" ;;
    none) selected='' ;;
  esac
  IFS=',' read -r -a specifications <<<"$selected"
  for specification in "${specifications[@]}"; do
    [[ -n "${specification%%@*}" && -z "${seen[${specification%%@*}]+x}" ]] || continue
    seen[${specification%%@*}]=1
    printf '%s\n' "$specification"
  done
}

# 入口可执行且真实路径位于 AGENT_CLI_ROOT 内时，输出真实路径。
agent_cli_entry_target() {
  local target
  target="$(readlink -f -- "$AGENT_CLI_MANAGER_ROOT/bin/$1" 2>/dev/null)" || return 1
  [[ -f "$target" && -x "$target" ]] && common_path_within "$target" "$AGENT_CLI_MANAGER_ROOT" || return 1
  printf '%s\n' "$target"
}

# 只读角色：只检查共享卷中是否有所选 CLI，不安装、不写入，缺失时报错并继续启动。
agent_cli_check_shared() {
  local specification name request output version
  while IFS= read -r specification; do
    name="${specification%%@*}"
    if ! agent_cli_entry_target "$name" >/dev/null; then
      agent_cli_log "ERROR: $name is not installed in shared $AGENT_CLI_MANAGER_ROOT; run tool-manager install" >&2
      continue
    fi
    [[ "$specification" == *@* && "$name" != agy ]] || continue
    request="${specification#*@}"
    [[ "$request" != latest && "$request" != stable ]] || continue
    output="$(timeout 15s "$AGENT_CLI_MANAGER_ROOT/bin/$name" --version 2>&1 || true)"
    version=unknown
    if [[ "$output" =~ ([0-9]+\.[0-9]+\.[0-9]+([+-][0-9A-Za-z.-]+)?) ]]; then version="${BASH_REMATCH[1]}"; fi
    agent_cli_version_matches "$version" "$request" ||
      agent_cli_log "WARNING: shared $name is $version, not $request; the shared entry is used as is" >&2
  done < <(agent_cli_selected_specifications)
}

# 输出入口当前指向的版本目录（releases/<name>/<目录>）。
agent_cli_current_release() {
  local name="$1" target
  target="$(agent_cli_entry_target "$name")" || return 0
  [[ "$target" == "$AGENT_CLI_MANAGER_ROOT/releases/$name/"* ]] || return 0
  target="${target#"$AGENT_CLI_MANAGER_ROOT/releases/$name/"}"
  printf '%s\n' "$AGENT_CLI_MANAGER_ROOT/releases/$name/${target%%/*}"
}

# 按新旧顺序输出版本目录：npm CLI 按版本号，agy 的安装目录没有版本号，按修改时间。
agent_cli_release_order() {
  local name="$1" directory="$AGENT_CLI_MANAGER_ROOT/releases/$1" release
  if [[ "$name" == agy ]]; then
    find "$directory" -mindepth 1 -maxdepth 1 -type d ! -name '.*' -printf '%T@\t%p\n' | sort -rn | cut -f2-
  else
    find "$directory" -mindepth 1 -maxdepth 1 -type d ! -name '.*' -printf '%f\n' | sort -Vr |
      while IFS= read -r release; do printf '%s/%s\n' "$directory" "$release"; done
  fi
}

# 共享卷中已安装 CLI 的名称。
agent_cli_installed_names() {
  local name
  local -a names=()
  IFS=',' read -r -a names <<<"$AGENT_CLI_ALL"
  for name in "${names[@]}"; do
    [[ -d "$AGENT_CLI_MANAGER_ROOT/releases/$name" || -L "$AGENT_CLI_MANAGER_ROOT/bin/$name" ]] && printf '%s\n' "$name"
  done
  return 0
}

# 列出已安装版本，* 标记入口当前指向的版本。
agent_cli_list() {
  local name current release marker output
  while IFS= read -r name; do
    current="$(agent_cli_current_release "$name")"
    if [[ -n "$current" ]]; then
      output="$(timeout 15s "$AGENT_CLI_MANAGER_ROOT/bin/$name" --version 2>/dev/null | head -n 1 || true)"
      printf '%-10s %s\n' "$name" "${output:-unknown version}"
    else
      printf '%-10s %s\n' "$name" 'no usable entry'
    fi
    while IFS= read -r release; do
      marker=' '
      [[ "$release" != "$current" ]] || marker='*'
      printf '  %s %s\n' "$marker" "${release#"$AGENT_CLI_MANAGER_ROOT/"}"
    done < <(agent_cli_release_order "$name")
  done < <(agent_cli_installed_names)
}

# 校验全部入口：目标存在、可运行且位于 AGENT_CLI_ROOT 内；所选 CLI 必须有入口。
agent_cli_verify() {
  local entry name target failed=0 specification
  for entry in "$AGENT_CLI_MANAGER_ROOT/bin"/*; do
    [[ -e "$entry" || -L "$entry" ]] || continue
    name="${entry##*/}"
    target="$(readlink -f -- "$entry" 2>/dev/null || true)"
    if [[ -z "$target" || ! -f "$target" || ! -x "$target" ]]; then
      agent_cli_log "verify: $name entry is broken" >&2; failed=1
    elif ! common_path_within "$target" "$AGENT_CLI_MANAGER_ROOT"; then
      agent_cli_log "verify: $name points outside $AGENT_CLI_MANAGER_ROOT ($target)" >&2; failed=1
    elif ! PATH="${AGENT_CLI_MANAGER_PATH:-$PATH}" timeout 15s "$entry" --version >/dev/null 2>&1; then
      agent_cli_log "verify: $name --version failed" >&2; failed=1
    fi
  done
  while IFS= read -r specification; do
    name="${specification%%@*}"
    [[ -e "$AGENT_CLI_MANAGER_ROOT/bin/$name" || -L "$AGENT_CLI_MANAGER_ROOT/bin/$name" ]] && continue
    agent_cli_log "verify: $name is selected but not installed" >&2; failed=1
  done < <(agent_cli_selected_specifications)
  return "$failed"
}

# 清理旧版本：每个 CLI 保留入口指向的版本，再按新旧保留其余版本，总数不超过 keep。
# 清理不检查进程，消费容器中仍在运行的、超出保留数量的旧版本会失效。
agent_cli_prune() {
  local keep="$1" dry_run="$2" fd name current release kept action=removing
  shift 2
  local -a names=("$@")
  [[ "$keep" =~ ^[1-9][0-9]{0,3}$ ]] || { agent_cli_log 'prune: keep must be a positive integer' >&2; return 1; }
  [[ -d "$AGENT_CLI_MANAGER_ROOT/releases" ]] || return 0
  if [[ "$dry_run" == 1 ]]; then action='would remove'; fi
  exec {fd}>"$AGENT_CLI_MANAGER_ROOT/.update.lock" || return 1
  if ! flock -n "$fd"; then
    exec {fd}>&-
    agent_cli_log 'prune: another update is running' >&2
    return 1
  fi
  if ((${#names[@]} == 0)); then mapfile -t names < <(agent_cli_installed_names); fi
  for name in "${names[@]}"; do
    [[ ",$AGENT_CLI_ALL," == *",$name,"* ]] || { agent_cli_log "prune: unsupported CLI $name" >&2; continue; }
    current="$(agent_cli_current_release "$name")"
    kept=0
    [[ -z "$current" ]] || kept=1
    while IFS= read -r release; do
      [[ "$release" != "$current" ]] || continue
      if ((kept < keep)); then kept=$((kept + 1)); continue; fi
      agent_cli_log "prune: $action ${release#"$AGENT_CLI_MANAGER_ROOT/"}"
      [[ "$dry_run" == 1 ]] || rm -rf -- "$release"
    done < <(agent_cli_release_order "$name")
    # 持锁期间没有安装在进行，残留的暂存目录和旧版目录可以删除，入口仍指向的旧版目录除外。
    for release in "$AGENT_CLI_MANAGER_ROOT/releases/$name"/.stage.* "$AGENT_CLI_MANAGER_ROOT/releases/$name"-*; do
      [[ -d "$release" ]] || continue
      ! common_path_within "$(readlink -f -- "$AGENT_CLI_MANAGER_ROOT/bin/$name" 2>/dev/null || true)" "$release" || continue
      agent_cli_log "prune: $action ${release#"$AGENT_CLI_MANAGER_ROOT/"}"
      [[ "$dry_run" == 1 ]] || rm -rf -- "$release"
    done
  done
  exec {fd}>&-
}
