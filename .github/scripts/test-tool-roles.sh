#!/usr/bin/env bash
# 离线验证 common 的工具角色：用假工具构造共享目录，检查 readonly 不写共享目录、
# 只选共享目录内的版本，manage 的 verify / prune 能识别并清理链接到卷外的版本，
# 以及 manage 维护的轨道让运行中的 readonly 容器不重启即用上新版本。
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
  agent_cli_profile_directory() { printf "%s/agent-cli\n" "$PROFILE"; }
  PATH="$(agent_cli_profile_directory)/bin:$PATH"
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
# 共享卷还没有轨道（旧版管理端）时直接链接版本目录。
test "$(readlink "$work/ro1/go/current")" = "$shared/extra-tools/go/releases/go1.27.0.bbbbbbbb"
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
grep -q 'WARNING: python@latest is not installed' <<<"$output"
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
# 清理后重算轨道。
for track in latest 1 1.27 1.27.0; do
  test "$(readlink "$shared/extra-tools/go/tracks/$track")" = ../releases/go1.27.0.bbbbbbbb
done
test ! -e "$shared/extra-tools/go/tracks/1.26"
test "$(readlink "$shared/extra-tools/uv/tracks/0")" = ../releases/0.9.0.cccccccc
# 保留入口指向的 1.0.0 和较新的 1.1.0。
test -e "$shared/agent-cli/releases/pi/1.0.0" && test -e "$shared/agent-cli/releases/pi/1.1.0"
test ! -e "$shared/agent-cli/releases/pi/0.9.0"

echo '== tracks: running readonly containers follow manager updates'
# 管理端安装（这里用假版本模拟）后执行 install，重算轨道。
manage_install() {
  # shellcheck disable=SC2016
  run mgr TOOLS_ROLE=manage AGENT_CLIS=none EXTRA_TOOLS= bash -euc "$prelude"'extra_tools_install "$EXTRA_TOOLS_ROOT"'
}
fake_release python 3.15.3.aaaaaaaa 3.15.3 bin/python 'Python 3.15.3'
manage_install
test "$(readlink "$shared/extra-tools/python/tracks/3.15")" = ../releases/3.15.3.aaaaaaaa
chmod -R a-w "$shared"
before="$(snapshot)"
# shellcheck disable=SC2016
run ro2 TOOLS_ROLE=readonly AGENT_CLIS=none EXTRA_TOOLS=go,python,node bash -euc "$prelude"'extra_tools_initialize'
run ro3 TOOLS_ROLE=readonly AGENT_CLIS=none EXTRA_TOOLS=go@1.27,python@3 bash -euc "$prelude"'extra_tools_initialize'
test "$(snapshot)" = "$before"
chmod -R u+w "$shared"
# 默认跟随主版本，Python 跟随次版本；请求更具体时跟随所请求的轨道。
test "$(readlink "$work/ro2/go/current")" = "$shared/extra-tools/go/tracks/1"
test "$(readlink "$work/ro2/python/current")" = "$shared/extra-tools/python/tracks/3.15"
test "$(readlink "$work/ro3/go/current")" = "$shared/extra-tools/go/tracks/1.27"
test "$(readlink "$work/ro3/python/current")" = "$shared/extra-tools/python/tracks/3.15"
# node 尚未安装：先链接到将来的轨道，并按固定清单生成入口。
test "$(readlink "$work/ro2/node/current")" = "$shared/extra-tools/node/tracks/latest"
test -L "$work/ro2/bin/npm"
if "$work/ro2/bin/node" --version 2>/dev/null; then exit 1; fi

fake_release go go1.27.1.eeeeeeee go1.27.1 bin/go 'go version go1.27.1 linux/amd64'
touch -d '1 hour ago' "$shared/extra-tools/go/releases/go1.27.1.eeeeeeee"
# overwrite 重装同一版本：轨道指向最近一次安装。
fake_release go go1.27.1.ffffffff go1.27.1 bin/go 'go version go1.27.1 linux/amd64'
fake_release python 3.15.4.bbbbbbbb 3.15.4 bin/python 'Python 3.15.4'
fake_release python 3.16.0.cccccccc 3.16.0 bin/python 'Python 3.16.0'
fake_release node 24.1.0.aaaaaaaa 24.1.0 bin/node 'v24.1.0'
fake_tool "$shared/extra-tools/node/releases/24.1.0.aaaaaaaa/bin/npm" '11.0.0'
fake_tool "$shared/extra-tools/node/releases/24.1.0.aaaaaaaa/bin/npx" '11.0.0'
manage_install
test "$(readlink "$shared/extra-tools/go/tracks/1.27.1")" = ../releases/go1.27.1.ffffffff
# 消费端不重启：go 和补丁版本 Python 立即切换，Python 次版本保持不变，node 装好即可用。
test "$("$work/ro2/bin/go" version)" = 'go version go1.27.1 linux/amd64'
test "$("$work/ro2/bin/python" --version)" = 'Python 3.15.4'
test "$("$work/ro3/bin/python" --version)" = 'Python 3.15.4'
test "$("$work/ro2/bin/node" --version)" = 'v24.1.0'
test "$("$work/ro2/bin/npm")" = '11.0.0'

# shellcheck disable=SC2016
output="$(run mgr TOOLS_ROLE=manage AGENT_CLIS=none EXTRA_TOOLS=go,python,node bash -euc "$prelude"'
  extra_tools_prune "$EXTRA_TOOLS_ROOT" 1 0 go
  extra_tools_verify "$EXTRA_TOOLS_ROOT"
  extra_tools_list "$EXTRA_TOOLS_ROOT"
' 2>&1)"
printf '%s\n' "$output"
grep -q 'go: track 1.27.0 removed' <<<"$output"
grep -Eq 'go1\.27\.1 .*go1\.27\.1\.ffffffff.*<- tracks: 1 1\.27 1\.27\.1 latest' <<<"$output"
test "$("$work/ro2/bin/go" version)" = 'go version go1.27.1 linux/amd64'

echo '== manage: automatic prune keeps versions per minor series'
for version in 1.26.1 1.26.2 1.26.3 1.27.2 1.27.3 1.27.4; do
  fake_release go "go$version.gggggggg" "go$version" bin/go "go version go$version linux/amd64"
done
# 管理端固定在较旧的补丁版本，自动清理不能删除它。
mkdir -p "$work/mgr/go"
ln -sfn "$shared/extra-tools/go/releases/go1.26.1.gggggggg" "$work/mgr/go/current"
# shellcheck disable=SC2016
run mgr TOOLS_ROLE=manage AGENT_CLIS=none EXTRA_TOOLS= bash -euc "$prelude"'
  EXTRA_TOOLS_PRUNE_SCOPE=minor extra_tools_prune "$EXTRA_TOOLS_ROOT" 1 1
  test -e "$EXTRA_TOOLS_ROOT/go/releases/go1.27.1.ffffffff"
  EXTRA_TOOLS_PRUNE_SCOPE=minor extra_tools_prune "$EXTRA_TOOLS_ROOT" 1 0
'
test "$(find "$shared/extra-tools/go/releases" -mindepth 1 -maxdepth 1 -printf '%f\n' | sort | xargs)" = \
  'go1.26.1.gggggggg go1.26.3.gggggggg go1.27.4.gggggggg'
test "$(readlink "$shared/extra-tools/go/tracks/1.26")" = ../releases/go1.26.3.gggggggg
test "$("$work/ro2/bin/go" version)" = 'go version go1.27.4 linux/amd64'
# python 不自动清理。
test -e "$shared/extra-tools/python/releases/3.15.3.aaaaaaaa"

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

echo '== existing images: no fixed entry is created unless static PATH uses it'
# shellcheck disable=SC2016
run legacy-entry AGENT_CLIS=none bash -euc "$prelude"'
  PATH=/usr/bin:/bin
  agent_cli_initialize
  test ! -e "$(agent_cli_profile_directory)"
'

echo '== CLI PATH: fresh exec environment follows the selected root'
fake_tool "$work/home/agent-cli/bin/cli-path-check" local
fake_tool "$shared/agent-cli/bin/cli-path-check" shared
fake_tool "$work/custom-cli/bin/cli-path-check" custom
for selection in local readonly custom; do
  role=local root='' expected=local
  case "$selection" in
    readonly) role=readonly root="$shared/agent-cli" expected=shared ;;
    custom) root="$work/custom-cli" expected=custom ;;
  esac
  before="$(snapshot)"
  # shellcheck disable=SC2016
  run "exec-$selection" TOOLS_ROLE="$role" AGENT_CLI_ROOT="$root" AGENT_CLIS=none bash -euc "$prelude"'
    agent_cli_initialize
    test "$(readlink "$(agent_cli_profile_directory)/bin")" = "$AGENT_CLI_ROOT/bin"
  '
  test "$(env -i PATH="$work/exec-$selection/agent-cli/bin:/usr/bin:/bin" cli-path-check)" = "$expected"
  test "$(snapshot)" = "$before"
done
# 更新共享入口后，无需再次初始化；新命令也无需重新枚举。
fake_tool "$shared/agent-cli/releases/path-test/next/cli-path-check" shared-next
ln -s ../releases/path-test/next/cli-path-check "$shared/agent-cli/bin/.cli-path-check-next"
mv -Tf "$shared/agent-cli/bin/.cli-path-check-next" "$shared/agent-cli/bin/cli-path-check"
test "$(env -i PATH="$work/exec-readonly/agent-cli/bin:/usr/bin:/bin" cli-path-check)" = shared-next
fake_tool "$shared/agent-cli/bin/cli-path-late" late
test "$(env -i PATH="$work/exec-readonly/agent-cli/bin:/usr/bin:/bin" cli-path-late)" = late
rm "$shared/agent-cli/bin/cli-path-check"
if env -i PATH="$work/exec-readonly/agent-cli/bin:/usr/bin:/bin" cli-path-check 2>/dev/null; then exit 1; fi
# 固定入口不能被已有的 /tmp 目录软链接重定向。
mkdir -p "$work/bad-entry" "$work/unrelated"
ln -s "$work/unrelated" "$work/bad-entry/agent-cli"
# shellcheck disable=SC2016
if run bad-entry AGENT_CLIS=none bash -euc "$prelude"'agent_cli_initialize' 2>/dev/null; then exit 1; fi
test -z "$(find "$work/unrelated" -mindepth 1 -print -quit)"
# 安装根目录与内部入口重叠时，明确报错而不生成循环链接。
# shellcheck disable=SC2016
if run reserved-entry AGENT_CLI_ROOT="$work/reserved-entry/agent-cli" AGENT_CLIS=none \
  bash -euc "$prelude"'agent_cli_initialize' 2>/dev/null; then exit 1; fi
test ! -e "$work/reserved-entry"

echo '== local updates: interpreted CLI through the fixed entry stays protected'
active_root="$work/active-cli"
# 不与宿主机上的真实 Agent 或同时运行的另一轮测试重名。
active_name="test-agent-cli-running-$BASHPID"
mkdir -p "$active_root/releases/$active_name/1.0.0/node_modules/.bin" "$active_root/bin"
printf '#!%s\nif (process.argv.includes("--version")) console.log("1.0.0");\nelse { require("node:fs").writeFileSync(process.argv[2], "ready"); setInterval(() => {}, 1000); }\n' \
  "$(command -v node)" >"$active_root/releases/$active_name/1.0.0/node_modules/.bin/$active_name"
chmod 755 "$active_root/releases/$active_name/1.0.0/node_modules/.bin/$active_name"
fake_tool "$active_root/releases/$active_name/2.0.0/node_modules/.bin/$active_name" 2.0.0
ln -s "../releases/$active_name/1.0.0/node_modules/.bin/$active_name" "$active_root/bin/$active_name"
# shellcheck disable=SC2016
run active-entry AGENT_CLI_ROOT="$active_root" ACTIVE_CLI_NAME="$active_name" AGENT_CLIS=none bash -euc "$prelude"'
  agent_cli_initialize
  "$(agent_cli_profile_directory)/bin/$ACTIVE_CLI_NAME" "$PROFILE/ready" &
  running_pid=$!
  trap '\''kill "$running_pid" 2>/dev/null || true; wait "$running_pid" 2>/dev/null || true'\'' EXIT
  for ((attempt = 0; attempt < 100; attempt++)); do
    [[ ! -e "$PROFILE/ready" ]] || break
    sleep 0.02
  done
  test -e "$PROFILE/ready"
  cmd="$(tr "\\0" " " <"/proc/$running_pid/cmdline")"
  [[ "$cmd" == *"$(agent_cli_profile_directory)/bin/$ACTIVE_CLI_NAME "* ]]
  agent_cli_is_running "$ACTIVE_CLI_NAME"
  agent_cli_update_one "$ACTIVE_CLI_NAME" unused-test-package 2.0.0
  test "$(readlink "$AGENT_CLI_ROOT/bin/$ACTIVE_CLI_NAME")" = "../releases/$ACTIVE_CLI_NAME/1.0.0/node_modules/.bin/$ACTIVE_CLI_NAME"
  agent_cli_prune_old "$ACTIVE_CLI_NAME" 2.0.0
  test -d "$AGENT_CLI_ROOT/releases/$ACTIVE_CLI_NAME/1.0.0"
  if TOOLS_ROLE=manage agent_cli_is_running "$ACTIVE_CLI_NAME"; then exit 1; fi
  kill "$running_pid"
  wait "$running_pid" 2>/dev/null || true
  trap - EXIT
  if agent_cli_is_running "$ACTIVE_CLI_NAME"; then exit 1; fi
  agent_cli_update_one "$ACTIVE_CLI_NAME" unused-test-package 2.0.0
  test "$("$ACTIVE_CLI_NAME" --version)" = 2.0.0
  test ! -e "$AGENT_CLI_ROOT/releases/$ACTIVE_CLI_NAME/1.0.0"
'

echo 'Tool roles: ok'
