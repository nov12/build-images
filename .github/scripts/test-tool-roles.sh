#!/usr/bin/env bash
# 离线验证 common 的工具角色：用假工具构造共享目录，检查 readonly 不写共享目录、
# 只选共享目录内的版本，manage 的 verify / prune 能识别并清理链接到卷外的版本。
set -euo pipefail

common="$(cd "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)/common"
work="$(mktemp -d)"
trap 'chmod -R u+w "$work"; rm -rf "$work"' EXIT
shared="$work/shared"

# 假工具：按名称输出版本号，足以通过 common 的版本探测。
fake_tool() {
  local path="$1" output="$2"
  mkdir -p "${path%/*}"
  printf '#!/bin/sh\necho "%s"\n' "$output" >"$path"
  chmod 755 "$path"
}

fake_release() {
  local name="$1" directory="$2" version="$3" binary="$4" output="$5"
  fake_tool "$shared/extra-tools/$name/releases/$directory/$binary" "$output"
  printf '%s\n' "$version" >"$shared/extra-tools/$name/releases/$directory/.version"
}

fake_release go go1.26.1.aaaaaaaa go1.26.1 bin/go 'go version go1.26.1 linux/amd64'
fake_release go go1.27.0.bbbbbbbb go1.27.0 bin/go 'go version go1.27.0 linux/amd64'
fake_release uv 0.9.0.cccccccc 0.9.0 uv 'uv 0.9.0'
# 以 local 角色采纳镜像内工具留下的版本：链接到卷外，版本号更高，共享角色不能选中。
fake_tool "$work/image/go/bin/go" 'go version go1.28.0 linux/amd64'
fake_tool "$work/image/go/bin/gofmt" ''
mkdir -p "$shared/extra-tools/go/releases/system-go1.28.0.dddddddd/bin"
ln -s "$work/image/go/bin/go" "$shared/extra-tools/go/releases/system-go1.28.0.dddddddd/bin/go"
printf 'go1.28.0\n' >"$shared/extra-tools/go/releases/system-go1.28.0.dddddddd/.version"

for version in 0.9.0 1.0.0 1.1.0; do
  fake_tool "$shared/agent-cli/releases/pi/$version/node_modules/.bin/pi" "$version"
done
mkdir -p "$shared/agent-cli/bin"
ln -s ../releases/pi/1.0.0/node_modules/.bin/pi "$shared/agent-cli/bin/pi"

snapshot() {
  find "$shared" -printf '%P %y %m %s %T@ %l\n' | LC_ALL=C sort | sha256sum
}

# 在隔离环境中运行：独立 HOME 和本容器目录，不使用调用者的 PATH 工具。
run() {
  local profile="$1"
  shift
  env -i PATH=/usr/bin:/bin HOME="$work/home" COMMON="$common" PROFILE="$work/$profile" \
    AGENT_CLI_ROOT="$shared/agent-cli" EXTRA_TOOLS_ROOT="$shared/extra-tools" "$@"
}

# shellcheck disable=SC2016
prelude='
  source "$COMMON/init.sh"
  extra_tools_profile_directory() { printf "%s\n" "$PROFILE"; }
'

echo '== readonly: newest shared versions, no writes'
chmod -R a-w "$shared"
before="$(snapshot)"
# shellcheck disable=SC2016
output="$(run ro1 TOOLS_ROLE=readonly AGENT_CLIS=pi,codex EXTRA_TOOLS= bash -euc "$prelude"'
  agent_cli_initialize
  extra_tools_initialize
  [[ ":$PATH:" == *":$AGENT_CLI_ROOT/bin:"* && ":$PATH:" == *":$PROFILE/bin:"* ]]
  go version
  uv --version
  pi
  if common_updates_enabled; then exit 1; fi
' 2>&1)"
printf '%s\n' "$output"
grep -q 'go version go1.27.0' <<<"$output"
grep -q 'ERROR: codex is not installed' <<<"$output"
test "$(readlink -f "$work/ro1/go/current")" = "$shared/extra-tools/go/releases/go1.27.0.bbbbbbbb"
test "$(snapshot)" = "$before"

echo '== readonly: requested version, missing tool reported'
# shellcheck disable=SC2016
output="$(run ro1 TOOLS_ROLE=readonly AGENT_CLIS=none EXTRA_TOOLS=go@1.26,python bash -euc "$prelude"'
  extra_tools_initialize
  go version
  if command -v uv; then exit 1; fi
' 2>&1)"
printf '%s\n' "$output"
grep -q 'go version go1.26.1' <<<"$output"
grep -q 'ERROR: python@latest is not installed' <<<"$output"
test "$(snapshot)" = "$before"
chmod -R u+w "$shared"

echo '== manage: verify rejects links outside the shared volume'
# shellcheck disable=SC2016
run mgr TOOLS_ROLE=manage AGENT_CLIS=pi EXTRA_TOOLS=go bash -euc "$prelude"'
  agent_cli_initialize
  agent_cli_verify
  if extra_tools_verify "$EXTRA_TOOLS_ROOT"; then exit 1; fi
  extra_tools_prune "$EXTRA_TOOLS_ROOT" 1 1
  extra_tools_prune "$EXTRA_TOOLS_ROOT" 1 0
  extra_tools_verify "$EXTRA_TOOLS_ROOT"
  agent_cli_prune 2 0
'
test ! -e "$shared/extra-tools/go/releases/system-go1.28.0.dddddddd"
test ! -e "$shared/extra-tools/go/releases/go1.26.1.aaaaaaaa"
test -e "$shared/extra-tools/go/releases/go1.27.0.bbbbbbbb"
test -e "$shared/extra-tools/uv/releases/0.9.0.cccccccc"
# 保留入口指向的 1.0.0 和较新的 1.1.0。
test -e "$shared/agent-cli/releases/pi/1.0.0" && test -e "$shared/agent-cli/releases/pi/1.1.0"
test ! -e "$shared/agent-cli/releases/pi/0.9.0"

echo '== local (default): image tools are still adopted'
# shellcheck disable=SC2016
run local1 AGENT_CLIS=none EXTRA_TOOLS=go@1.28 TOOLS_UPDATE_INTERVAL=0 \
  PATH="$work/image/go/bin:/usr/bin:/bin" EXTRA_TOOLS_ROOT="$work/local-store" bash -euc "$prelude"'
  extra_tools_initialize
  go version
'
test "$(readlink -f "$work/local1/go/current/bin/go")" = "$work/image/go/bin/go"

echo '== invalid role is rejected'
# shellcheck disable=SC2016
if run bad TOOLS_ROLE=shared AGENT_CLIS=none bash -euc "$prelude"'agent_cli_initialize' 2>/dev/null; then exit 1; fi

echo 'Tool roles: ok'
