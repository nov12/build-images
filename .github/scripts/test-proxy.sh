#!/usr/bin/env bash
# 验证 common/proxy.sh：未设置代理时不改环境；设置后补齐大小写、回环直连并启用 Node 代理。
set -euo pipefail

target_script="$(cd "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)/common/proxy.sh"

run() {
  env -i PATH="$PATH" TARGET_SCRIPT="$target_script" "$@"
}

# shellcheck disable=SC2016
run bash -euc 'source "$TARGET_SCRIPT"; common_proxy_environment; ! env | grep -qiE "^((https?|all|no)_proxy|NODE_USE_ENV_PROXY)="'

# shellcheck disable=SC2016
run https_proxy=http://proxy:3128 NO_PROXY=db bash -euc '
  source "$TARGET_SCRIPT"
  common_proxy_environment
  test "$HTTPS_PROXY" = http://proxy:3128
  test "$NO_PROXY" = db,localhost,127.0.0.1,::1
  test "$no_proxy" = "$NO_PROXY"
  test "$NODE_USE_ENV_PROXY" = 1
'

# shellcheck disable=SC2016
run HTTP_PROXY=http://proxy:3128 no_proxy=localhost NODE_USE_ENV_PROXY=0 bash -euc '
  source "$TARGET_SCRIPT"
  common_proxy_environment
  test "$http_proxy" = http://proxy:3128
  test "$NO_PROXY" = localhost,127.0.0.1,::1
  test "$NODE_USE_ENV_PROXY" = 0
'

echo 'proxy normalization: ok'
