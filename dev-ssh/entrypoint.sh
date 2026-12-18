#!/usr/bin/env bash
# 通用 SSH 开发机：以数字用户运行，公钥登录；工具链默认只读使用 tool-manager 维护的共享卷。
set -Eeuo pipefail

if (( $# == 0 )); then
  echo 'Usage: entrypoint command [args...]' >&2
  exit 64
fi

USER_NAME="${USER_NAME:-apple}"
export TZ="${TZ:-Asia/Singapore}"
PUBLIC_KEY="${PUBLIC_KEY:-}"
CONFIG_DIR="${CONFIG_DIR:-/config}"
SSH_CONFIG_DIR="${CONFIG_DIR}/ssh"
SSH_LISTEN_PORT="${SSH_LISTEN_PORT:-22}"

# shellcheck source=../common/init.sh
source /usr/local/lib/container-common/init.sh
# SSH 会话不继承容器环境，先补齐代理变量再写入 SetEnv。
common_proxy_environment
tools_role >/dev/null
if [[ "$1" == sshd ]]; then shift; set -- /usr/sbin/sshd "$@"; fi

if [[ "$(id -u)" == 0 ]]; then
  echo '[error] dev-ssh runs as a numeric non-root user; set user: "PUID:PGID" in Compose' >&2
  exit 1
fi

path_prepend() {
  [[ ":$PATH:" == *":$1:"* ]] || PATH="$1:$PATH"
}

# 数字用户没有系统家目录，使用登录名对应的 home 挂载点。
if [[ "${HOME:-/}" == / || "$HOME" == /root ]]; then
  export HOME="/home/$USER_NAME"
fi
AGENT_CLI_ROOT="$(agent_cli_root)"
EXTRA_TOOLS_ROOT="$(extra_tools_root)"
export AGENT_CLI_ROOT EXTRA_TOOLS_ROOT
common_python_environment
path_prepend "$(extra_tools_profile_directory)/bin"
path_prepend "$AGENT_CLI_ROOT/bin"
export PATH

if [[ "$1" != /usr/sbin/sshd ]]; then
  common_initialize
  exec "$@"
fi

write_ssh_environment() {
  local variable value
  printf 'SetEnv' >> "$SSHD_CONFIG"
  for variable in LANG TZ PATH TOOLS_ROLE AGENT_CLI_ROOT EXTRA_TOOLS_ROOT PYTHON_PACKAGES_ROOT UV_ENVIRONMENTS_ROOT UV_PYTHON_INSTALL_DIR UV_PYTHON_DOWNLOADS UV_TOOL_DIR PIP_TARGET GOPATH GOCACHE GOMODCACHE GOTOOLCHAIN GOPROXY GOPRIVATE GOFLAGS PYTHONPATH PYTHONDONTWRITEBYTECODE PIP_DISABLE_PIP_VERSION_CHECK PIP_NO_CACHE_DIR HTTP_PROXY HTTPS_PROXY ALL_PROXY NO_PROXY http_proxy https_proxy all_proxy no_proxy NODE_USE_ENV_PROXY LD_PRELOAD NSS_WRAPPER_PASSWD NSS_WRAPPER_GROUP; do
    [[ -v "$variable" ]] || continue
    value="${!variable}"
    value="${value//\\/\\\\}"
    value="${value//\"/\\\"}"
    printf ' "%s=%s"' "$variable" "$value" >> "$SSHD_CONFIG"
  done
  printf '\n' >> "$SSHD_CONFIG"
}

common_prepare_user "$USER_NAME"
mkdir -p "$SSH_CONFIG_DIR" "$HOME/.ssh"
chmod 700 "$HOME/.ssh"
if [[ -n "$PUBLIC_KEY" ]]; then
  printf '%s\n' "$PUBLIC_KEY" > "$HOME/.ssh/authorized_keys"
  chmod 600 "$HOME/.ssh/authorized_keys"
fi
# 持久化主机密钥，重建容器后服务器身份不变。
for TYPE in ed25519 rsa; do
  KEY="$SSH_CONFIG_DIR/ssh_host_${TYPE}_key"
  if [[ ! -f "$KEY" ]]; then
    ssh-keygen -q -N '' -t "$TYPE" -f "$KEY"
  fi
done

# 无需系统账户、PAM 或特权切换；SSH 登录后仍使用当前 UID/GID。
SSHD_CONFIG="$SSH_CONFIG_DIR/sshd_config"
cat > "$SSHD_CONFIG" <<CONFIG
Port $SSH_LISTEN_PORT
HostKey "$SSH_CONFIG_DIR/ssh_host_ed25519_key"
HostKey "$SSH_CONFIG_DIR/ssh_host_rsa_key"
PidFile "$SSH_CONFIG_DIR/sshd.pid"
UsePAM no
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
PubkeyAuthentication yes
AuthorizedKeysFile .ssh/authorized_keys
AllowUsers $USER_NAME
Subsystem sftp internal-sftp
CONFIG
write_ssh_environment
/usr/sbin/sshd -t -f "$SSHD_CONFIG"

echo "[init] User: $USER_NAME ($(id -u):$(id -g)), SSH port: $SSH_LISTEN_PORT, tools: $(tools_role)"

# 只读角色只生成本容器入口，很快完成，先就绪再接受登录；local 角色后台安装和定时更新，不阻塞 SSH。
if [[ "$(tools_role)" == readonly ]]; then
  common_run_updates || echo '[warn] Shared tools setup failed; continuing' >&2
else
  common_run_updates &
fi
exec "$@" -f "$SSHD_CONFIG"
