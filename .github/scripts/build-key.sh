#!/usr/bin/env bash
# 计算镜像构建输入摘要：解析出的版本值、common/、项目目录、构建用 CI 脚本和对应工作流。
# 整目录参与计算，新增文件无需再登记；Compose 示例、.env.example 和文档不进镜像，不参与计算。
# 用法：build-key.sh <项目目录> [版本值...]
set -euo pipefail

project="${1:?Usage: build-key.sh <project> [value...]}"
shift
[[ -d "$project" && -f ".github/workflows/$project.build.yml" ]]

{
  printf '%s\n' "$@"
  find common "$project" -type f \
    ! -name 'compose*.yml' ! -name '.env.example' ! -name '*.md' -print0 | LC_ALL=C sort -z | xargs -0 sha256sum
  sha256sum .github/scripts/build-key.sh .github/scripts/resolve-toolchains.sh .github/scripts/resolve-release.py \
    ".github/workflows/$project.build.yml" .github/workflows/docker-release.yml
  # 冒烟脚本变更也必须重新验证，不能命中旧摘要后跳过整个镜像任务。
  if grep -qF '.github/scripts/test-shared-tools.sh' ".github/workflows/$project.build.yml"; then
    sha256sum .github/scripts/test-shared-tools.sh
  fi
} | sha256sum | cut -d ' ' -f1
