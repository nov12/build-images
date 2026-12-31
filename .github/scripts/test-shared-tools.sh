#!/usr/bin/env bash
# 共享工具冒烟测试：管理端安装到临时共享目录，只读消费者以其他 UID 使用，且不写入共享目录。
# 用法：CHECK_IMAGE=<本地镜像> test-shared-tools.sh tool-manager | dev-ssh | system-tools | agent-cli-path
#   tool-manager  镜像为 tool-manager：install / verify / list / prune / daemon，并以只读角色消费；
#                 运行中的只读容器通过轨道不重启即用上新版本
#   dev-ssh       镜像为 dev-ssh：以 manage 角色准备共享目录，再以只读角色 SSH 登录检查
#   system-tools  镜像自带 Go/Python（dev-go）：local 角色会链接镜像内工具，manage 角色不会
#   agent-cli-path 离线检查本地、只读共享、自定义根目录的 docker exec PATH 和更新跟随
set -euo pipefail

image="${CHECK_IMAGE:?CHECK_IMAGE is required}"
mode="${1:?Usage: test-shared-tools.sh tool-manager|dev-ssh|system-tools|agent-cli-path}"
work="$(mktemp -d "${RUNNER_TEMP:-/tmp}/shared-tools.XXXXXXXX")"
uid="$(id -u)" gid="$(id -g)"
container=''

cleanup() {
  if [[ -n "$container" ]]; then
    docker logs "$container" || true
    docker rm -f "$container" >/dev/null || true
  fi
  chmod -R u+w "$work" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT

log() {
  printf '\n== %s\n' "$*"
}

shared_mounts() {
  local option="${1:-}"
  printf '%s\n' -v "$work/shared/agent-cli:/opt/shared/agent-cli$option" \
    -v "$work/shared/extra-tools:/opt/shared/extra-tools$option"
}

# 共享目录的内容、权限和时间戳摘要，用于确认只读消费前后没有写入。
snapshot() {
  find "$work/shared" -printf '%P %y %m %s %T@ %l\n' | LC_ALL=C sort | sha256sum
}

# 在容器内检查：共享目录中的全部链接都解析到 /opt/shared 内，文件对其他用户可读。
# shellcheck disable=SC2016
inside_check='
  while IFS= read -r -d "" link; do
    target="$(readlink -f -- "$link" || true)"
    case "$target" in
      /opt/shared/*) ;;
      *) printf "link outside shared volume: %s -> %s\n" "$link" "$(readlink -- "$link")" >&2; exit 1 ;;
    esac
  done < <(find /opt/shared -type l -print0)
  unreadable="$(find /opt/shared -mindepth 2 \( -path "/opt/shared/agent-cli/.*" -o -path "/opt/shared/extra-tools/.*" \
    -o -path /opt/shared/extra-tools/cache \) -prune -o \
    \( -type d ! -perm -o=rx -o -type f ! -perm -o=r \) -print -quit)"
  test -z "$unreadable" || { printf "not readable by other users: %s\n" "$unreadable" >&2; exit 1; }
'

# 只读消费者中的命令及其真实路径都来自共享目录。
# shellcheck disable=SC2016
consumer_check='
  set -euo pipefail
  go version
  python --version
  uv --version
  for tool in go python uv; do
    target="$(readlink -f "/tmp/extra-tools/$tool/current")"
    [[ "$target" == /opt/shared/extra-tools/* ]] || { echo "$tool resolves to $target" >&2; exit 1; }
  done
  [[ "$(readlink -f "$(go env GOROOT)")" == /opt/shared/extra-tools/* ]]
  [[ "$(python -c "import os, sys; print(os.path.realpath(sys.executable))")" == /opt/shared/extra-tools/* ]]
  [[ "$(readlink -f /tmp/extra-tools/uv/current/uv)" == /opt/shared/extra-tools/* ]]
'

mkdir -p "$work/shared/agent-cli" "$work/shared/extra-tools"

case "$mode" in
  agent-cli-path)
    for selection in local shared custom; do
      log "direct docker exec CLI lookup: $selection"
      root=/home/node/agent-cli
      expected=local-cli
      options=()
      if [[ "$selection" != local ]]; then
        root=/opt/shared/agent-cli
        if [[ "$selection" == custom ]]; then root=/custom/agent-cli; fi
        options=(-e TOOLS_ROLE=readonly -e "AGENT_CLI_ROOT=$root" -v "$work/shared/agent-cli:$root:ro")
        mkdir -p "$work/shared/agent-cli/bin" "$work/shared/agent-cli/releases/path/v1" "$work/shared/agent-cli/releases/path/v2"
        for version in v1 v2; do
          printf '#!/bin/sh\necho shared-%s\n' "$version" >"$work/shared/agent-cli/releases/path/$version/codex"
          chmod 755 "$work/shared/agent-cli/releases/path/$version/codex"
        done
        ln -sfn ../releases/path/v1/codex "$work/shared/agent-cli/bin/codex"
        expected=shared-v1
      fi
      before="$(snapshot)"
      container="$(docker run -d --network none --read-only --user 12345:23456 \
        --tmpfs /tmp:uid=12345,gid=23456,mode=700 \
        --tmpfs /home/node:exec,uid=12345,gid=23456,mode=700 \
        -e AGENT_CLIS=none -e EXTRA_TOOLS=none -e PYTHON_PACKAGES=none -e CLI_UPDATE_INTERVAL=0 \
        "${options[@]}" --entrypoint /usr/bin/env "$image" \
        -u LD_PRELOAD /usr/local/lib/container-common/entrypoint.sh sleep infinity)"
      # 等待初始化；下面执行 CLI 时不用 shell 重算 PATH，也不继承入口进程的导出。
      # shellcheck disable=SC2016
      timeout 30s docker exec "$container" /usr/bin/env -u LD_PRELOAD sh -ec '
        until test -L /tmp/agent-cli/bin; do sleep 0.1; done
      '
      test "$(docker exec "$container" readlink /tmp/agent-cli/bin)" = "$root/bin"
      # 共享模式也留下旧本地 CLI，防止静态 PATH 优先级错误或缺失时意外回退。
      # shellcheck disable=SC2016
      docker exec "$container" sh -ec '
        mkdir -p "$HOME/agent-cli/bin"
        printf "#!/bin/sh\necho local-cli\n" >"$HOME/agent-cli/bin/codex"
        chmod 755 "$HOME/agent-cli/bin/codex"
      '
      test "$(docker exec "$container" codex --version)" = "$expected"
      test "$(snapshot)" = "$before"
      if [[ "$selection" != local ]]; then
        ln -s ../releases/path/v2/codex "$work/shared/agent-cli/bin/.codex-next"
        mv -Tf "$work/shared/agent-cli/bin/.codex-next" "$work/shared/agent-cli/bin/codex"
        test "$(docker exec "$container" codex --version)" = shared-v2
        printf '#!/bin/sh\necho late-cli\n' >"$work/shared/agent-cli/bin/cli-path-late"
        chmod 755 "$work/shared/agent-cli/bin/cli-path-late"
        test "$(docker exec "$container" cli-path-late)" = late-cli
        rm "$work/shared/agent-cli/bin/codex"
        if docker exec "$container" codex --version >/dev/null 2>&1; then
          echo 'Missing shared CLI fell back to another installation' >&2
          exit 1
        fi
      fi
      docker rm -f "$container" >/dev/null
      container=''
    done
    ;;
  tool-manager)
    mapfile -t mounts < <(shared_mounts)
    manager=(docker run --rm --user "$uid:$gid" "${mounts[@]}" -e AGENT_CLIS=pi -e "EXTRA_TOOLS=uv,go,python" "$image")

    log 'readonly consumer starts before the tools are updated'
    # 先只装旧版 go；消费者跟随 go 主版本轨道，python 尚未安装。
    docker run --rm --user "$uid:$gid" "${mounts[@]}" -e AGENT_CLIS=none -e EXTRA_TOOLS=go@1.25.0 "$image" install
    mapfile -t ro_mounts < <(shared_mounts :ro)
    container="$(docker run -d --network none --user 12345:23456 "${ro_mounts[@]}" \
      -e HOME=/tmp/consumer -e TOOLS_ROLE=readonly -e AGENT_CLIS=none -e EXTRA_TOOLS=go,python \
      --entrypoint /usr/bin/env "$image" -u LD_PRELOAD /usr/local/lib/container-common/entrypoint.sh sleep infinity)"
    # shellcheck disable=SC2016
    timeout 60s bash -c 'until docker exec "$1" test -L /tmp/extra-tools/bin/python; do sleep 1; done' _ "$container"
    test "$(docker exec "$container" go env GOVERSION)" = go1.25.0
    if docker exec "$container" python --version; then exit 1; fi

    log 'install into the shared directories'
    "${manager[@]}" update

    log 'the running consumer follows the tracks without restarting'
    go_version="$(docker exec "$container" go env GOVERSION)"
    printf 'Consumer Go: %s\n' "$go_version"
    [[ "$go_version" != go1.25.0 ]]
    docker exec "$container" python --version
    docker rm -f "$container" >/dev/null
    container=''
    "${manager[@]}" verify
    "${manager[@]}" list
    releases="$(find "$work/shared" -path '*/releases/*' -mindepth 3 -maxdepth 3 -type d | LC_ALL=C sort)"
    log 'install again reuses installed versions'
    "${manager[@]}" install
    test "$(find "$work/shared" -path '*/releases/*' -mindepth 3 -maxdepth 3 -type d | LC_ALL=C sort)" = "$releases"
    log 'prune keeps the selected versions'
    "${manager[@]}" prune --keep 1 --dry-run
    "${manager[@]}" prune --keep 1
    "${manager[@]}" verify
    docker run --rm --user "$uid:$gid" "${mounts[@]}" --entrypoint /usr/bin/env "$image" -u LD_PRELOAD bash -ec "$inside_check"

    log 'default daemon keeps running, repeats the update and removes old versions'
    # 默认保留 2 个：入口指向的版本和较新的 0.0.2。
    mkdir -p "$work/shared/agent-cli/releases/pi/0.0.1" "$work/shared/agent-cli/releases/pi/0.0.2"
    container="$(docker run -d --user "$uid:$gid" "${mounts[@]}" -e AGENT_CLIS=pi -e "EXTRA_TOOLS=uv,go,python" \
      -e CLI_INSTALL_MODE=skip -e TOOLS_INSTALL_MODE=skip -e UPDATE_INTERVAL=1 "$image")"
    # shellcheck disable=SC2016
    timeout 300s bash -c '
      until (($(docker logs "$1" 2>&1 | grep -c "next update in") >= 2)); do
        [[ "$(docker inspect -f "{{.State.Running}}" "$1")" == true ]] || { echo "daemon exited" >&2; exit 1; }
        sleep 1
      done' _ "$container"
    docker logs "$container" >"$work/daemon.log" 2>&1
    test "$(grep -c 'verify: ok' "$work/daemon.log")" -ge 2
    if grep -q 'update cycle failed' "$work/daemon.log"; then exit 1; fi
    test ! -e "$work/shared/agent-cli/releases/pi/0.0.1"
    test -e "$work/shared/agent-cli/releases/pi/0.0.2"
    docker stop -t 10 "$container" >/dev/null
    docker rm "$container" >/dev/null
    container=''
    status=0
    docker run --rm --user "$uid:$gid" "${mounts[@]}" -e UPDATE_INTERVAL=0 "$image" || status=$?
    test "$status" = 64
    status=0
    docker run --rm --user "$uid:$gid" "${mounts[@]}" -e PRUNE_KEEP=all "$image" || status=$?
    test "$status" = 64

    log 'readonly consumer with another UID'
    before="$(snapshot)"
    mapfile -t mounts < <(shared_mounts :ro)
    docker run --rm --network none --user 12345:23456 "${mounts[@]}" \
      -e HOME=/tmp/consumer -e TOOLS_ROLE=readonly -e AGENT_CLIS=pi -e EXTRA_TOOLS= \
      --entrypoint /usr/bin/env "$image" -u LD_PRELOAD /usr/local/lib/container-common/entrypoint.sh \
      bash -ec "$consumer_check"'
        pi --version
        [[ "$(readlink -f "$(command -v pi)")" == /opt/shared/agent-cli/* ]]'
    test "$(snapshot)" = "$before"
    ;;

  dev-ssh)
    log 'prepare the shared directories with the manage role'
    mapfile -t mounts < <(shared_mounts)
    docker run --rm --user "$uid:$gid" "${mounts[@]}" -e HOME=/tmp/manager \
      -e TOOLS_ROLE=manage -e AGENT_CLIS=none -e EXTRA_TOOLS=uv,go,python "$image" bash -ec "$inside_check"

    log 'readonly SSH logins'
    before="$(snapshot)"
    mapfile -t mounts < <(shared_mounts :ro)
    key="$work/client-key"
    ssh-keygen -q -t ed25519 -N '' -f "$key"
    for run_as in 666:666 12345:23456; do
      container="$(docker run -d --network none --user "$run_as" "${mounts[@]}" \
        --tmpfs "/home/apple:uid=${run_as%:*},gid=${run_as#*:},mode=700" \
        --tmpfs "/config:uid=${run_as%:*},gid=${run_as#*:},mode=700" \
        --tmpfs "/go:uid=${run_as%:*},gid=${run_as#*:},mode=700" \
        -e PUBLIC_KEY="$(cat "$key.pub")" -e SSH_LISTEN_PORT=22222 "$image")"
      docker exec -i "$container" sh -c 'umask 077; cat > /tmp/client-key' < "$key"
      # shellcheck disable=SC2016
      timeout 60s docker exec -e CONSUMER_CHECK="$consumer_check" -e EXPECTED_USER="$run_as" "$container" bash -ec '
        until (echo >/dev/tcp/127.0.0.1/22222) 2>/dev/null; do sleep 0.1; done
        login() {
          ssh -F /dev/null -p 22222 -i /tmp/client-key -o BatchMode=yes -o ConnectTimeout=5 \
            -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null apple@127.0.0.1 "$@"
        }
        path="$(login "printf %s \"\$PATH\"")"
        printf "SSH PATH: %s\n" "$path"
        [[ ":$path:" == *:/opt/shared/agent-cli/bin:* && ":$path:" == *:/tmp/extra-tools/bin:* ]]
        test "$(login "printf %s:%s \"\$(id -u)\" \"\$(id -g)\"")" = "$EXPECTED_USER"
        login "$(printf "bash -c %q" "$CONSUMER_CHECK")"
        login "bash -lc \"go version && python --version\""
      '
      docker rm -f "$container" >/dev/null
      container=''
    done
    test "$(snapshot)" = "$before"
    ;;

  system-tools)
    go_version="$(docker run --rm --entrypoint /usr/bin/env "$image" -u LD_PRELOAD go env GOVERSION)"
    python_version="$(docker run --rm --entrypoint /usr/bin/env "$image" -u LD_PRELOAD python3 -c 'import sys; print("%d.%d" % sys.version_info[:2])')"
    go_version="${go_version#go}"
    tools="go@${go_version%.*},python@$python_version"
    printf 'Image tools: %s\n' "$tools"
    # 两次运行只有角色不同；local 结果作为对照，证明镜像内工具确实会被采纳。
    run_role() {
      local role="$1" directory="$2"
      mkdir -p "$directory"
      docker run --rm "${@:3}" --user "$uid:$gid" -e HOME=/tmp/manager \
        -v "$directory:/opt/shared/extra-tools" -e EXTRA_TOOLS_ROOT=/opt/shared/extra-tools \
        -e TOOLS_ROLE="$role" -e AGENT_CLIS=none -e EXTRA_TOOLS="$tools" -e TOOLS_UPDATE_INTERVAL=0 \
        "$image" bash -ec '
          readlink -f /tmp/extra-tools/go/current /tmp/extra-tools/python/current
          go env GOROOT
          find /opt/shared/extra-tools -type l -lname "/usr/*" -printf "%p -> %l\n" | tee /tmp/outside
          if [[ "$TOOLS_ROLE" == local ]]; then test -s /tmp/outside; else test ! -s /tmp/outside; fi
          if [[ "$TOOLS_ROLE" == manage ]]; then
            [[ "$(readlink -f "$(go env GOROOT)")" == /opt/shared/extra-tools/* ]]
            [[ "$(python -c "import os, sys; print(os.path.realpath(sys.executable))")" == /opt/shared/extra-tools/* ]]
          fi
        '
    }
    log 'local role adopts image tools (control)'
    run_role local "$work/local" --network none
    log 'manage role installs into the shared directory'
    run_role manage "$work/shared/extra-tools"
    docker run --rm --user "$uid:$gid" -v "$work/shared/extra-tools:/opt/shared/extra-tools:ro" \
      --entrypoint /usr/bin/env "$image" -u LD_PRELOAD bash -ec "$inside_check"
    ;;

  *) printf 'Unknown mode: %s\n' "$mode" >&2; exit 64 ;;
esac

log "$mode: ok"
