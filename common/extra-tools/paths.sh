#!/usr/bin/env bash

# 工具访问角色：local 自行安装（默认）；manage 集中维护共享卷；readonly 只读使用共享卷。
tools_role() {
  case "${TOOLS_ROLE:-local}" in
    local | manage | readonly) printf '%s\n' "${TOOLS_ROLE:-local}" ;;
    *) printf '[tools] TOOLS_ROLE must be local, manage or readonly\n' >&2; return 1 ;;
  esac
}

# 路径（已规范化）等于根目录或位于其下。
common_path_within() {
  [[ "$1" == "$2" || "$1" == "$2/"* ]]
}

# mktemp -d 创建的目录只有属主可读；管理端发布到共享卷的目录按 umask 开放给其他 UID 的消费者。
common_shared_directory_mode() {
  [[ "${TOOLS_ROLE:-local}" != manage ]] || chmod -- "$(umask -S)" "$1"
}

extra_tools_root() {
  realpath -m -- "${EXTRA_TOOLS_ROOT:-$HOME/extra-tools}"
}

# Version selections and command entries belong to this container, not the volume.
extra_tools_profile_directory() {
  printf '%s\n' /tmp/extra-tools
}

agent_cli_root() {
  realpath -m -- "${AGENT_CLI_ROOT:-$HOME/agent-cli}"
}

# 固定入口供 docker exec 使用；实际安装根目录仍由当前容器配置决定。
agent_cli_profile_directory() {
  printf '%s\n' /tmp/agent-cli
}

python_packages_root() {
  realpath -m -- "${PYTHON_PACKAGES_ROOT:-$HOME/pythonlib}"
}

uv_environments_root() {
  realpath -m -- "${UV_ENVIRONMENTS_ROOT:-$HOME/uvenvs}"
}
