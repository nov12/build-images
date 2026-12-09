#!/usr/bin/env bash
# 解析构建用工具链版本：始终解析 Node LTS，参数可追加 bun、corepack、uv、go、python。
# 作为基础镜像的工具链从官方镜像的浮动标签读取版本（如 node:lts-trixie-slim），而非上游发布索引：
# 官方镜像通常晚于上游发版数小时到数天，且按架构分别推送，直接按上游版本拉取会找不到镜像或缺少架构。
# 用法：resolve-toolchains.sh [bun|corepack|uv|go|python...]
set -euo pipefail
shopt -s inherit_errexit

metadata="$(mktemp -d)"
trap 'rm -rf "$metadata"' EXIT
architectures=(amd64 arm64)

# 输出 <registry> <repository> <tag>；未写 registry 时为 Docker Hub，单段名称补 library/。
image_reference() {
  local name="${1%:*}" tag="${1##*:}" host
  host="${name%%/*}"
  if [[ "$name" == */* && "$host" == *[.:]* ]]; then
    name="${name#*/}"
  else
    host=registry-1.docker.io
    [[ "$name" == */* ]] || name="library/$name"
  fi
  printf '%s %s %s\n' "$host" "$name" "$tag"
}

# 按 registry 返回的 Bearer 质询匿名获取拉取令牌，适用于 Docker Hub、GHCR 等。
registry_token() {
  local challenge realm service
  challenge="$(curl -sS --retry 3 --max-time 30 -o /dev/null -D - "https://$1/v2/" | tr -d '\r' \
    | sed -n 's/^[Ww][Ww][Ww]-[Aa]uthenticate: *[Bb]earer //p')"
  realm="$(sed -nE 's/.*realm="([^"]*)".*/\1/p' <<<"$challenge")"
  service="$(sed -nE 's/.*service="([^"]*)".*/\1/p' <<<"$challenge")"
  [[ -n "$realm" ]] || { printf 'Unsupported registry authentication for %s\n' "$1" >&2; return 1; }
  curl -fsSL --retry 3 --max-time 30 -G "$realm" --data-urlencode "service=$service" \
    --data-urlencode "scope=repository:$2:pull" | jq -er '.token // .access_token'
}

# 逐个架构输出镜像版本；filter 为从镜像配置中取版本的 jq 表达式，任一架构缺失即失败。
image_versions() {
  local reference="$1" filter="$2" host repository tag token index digest config version architecture
  local -a auth
  read -r host repository tag <<<"$(image_reference "$reference")"
  token="$(registry_token "$host" "$repository")"
  auth=(-H "Authorization: Bearer $token")
  index="$(curl -fsSL --retry 5 --max-time 30 "${auth[@]}" \
    -H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json' \
    "https://$host/v2/$repository/manifests/$tag")" \
    || { printf '::error::%s is not published\n' "$reference" >&2; return 1; }
  for architecture in "${architectures[@]}"; do
    digest="$(jq -er --arg architecture "$architecture" 'first(.manifests[]?
      | select(.platform.os == "linux" and .platform.architecture == $architecture) | .digest)' <<<"$index")" \
      || { printf '::error::%s has no linux/%s image yet\n' "$reference" "$architecture" >&2; return 1; }
    config="$(curl -fsSL --retry 5 --max-time 30 "${auth[@]}" \
      -H 'Accept: application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json' \
      "https://$host/v2/$repository/manifests/$digest" | jq -er .config.digest)"
    # 镜像层存储会重定向到其他主机，curl 不会把 Authorization 带过去。
    version="$(curl -fsSL --retry 5 --max-time 60 "${auth[@]}" "https://$host/v2/$repository/blobs/$config" \
      | jq -er "$filter")"
    [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
      || { printf '::error::%s (linux/%s) has no x.y.z version: %s\n' "$reference" "$architecture" "$version" >&2; return 1; }
    printf '%s\n' "$version"
  done
}

# 用法：image_version <浮动标签> <构建拉取的标签，{v} 为版本> <jq 表达式>
# 推送过程中浮动标签各架构可能指向不同版本，取各架构都已有的最旧版本，并确认固定标签各架构齐全且版本一致。
image_version() {
  local floating="$1" template="$2" filter="$3" versions version pinned
  versions="$(image_versions "$floating" "$filter")"
  version="$(sort -V <<<"$versions" | head -n 1)"
  if [[ "$(sort -u <<<"$versions" | wc -l)" -gt 1 ]]; then
    printf '::notice::%s is still rolling out (%s), using %s\n' "$floating" "$(sort -u <<<"$versions" | paste -sd ' ')" "$version" >&2
  fi
  pinned="${template//\{v\}/$version}"
  [[ "$(image_versions "$pinned" "$filter" | sort -u)" == "$version" ]] \
    || { printf '::error::%s does not contain %s for every architecture\n' "$pinned" "$version" >&2; return 1; }
  printf '%s\n' "$version"
}

env_version() { printf 'last(.config.Env[] | select(startswith("%s=")) | ltrimstr("%s="))' "$1" "$1"; }
label_version='.config.Labels["org.opencontainers.image.version"]'

node_version="$(image_version node:lts-trixie-slim 'node:{v}-trixie-slim' "$(env_version NODE_VERSION)")"
printf 'node_version=%s\n' "$node_version" >> "$GITHUB_OUTPUT"
curl -fsSL --retry 3 --max-time 60 "https://nodejs.org/dist/v$node_version/SHASUMS256.txt" > "$metadata/node-checksums.txt"
{
  printf '### Resolved toolchains\n\nNode LTS: `%s` (official node:lts-trixie-slim image)\n\n' "$node_version"
  for architecture in x64 arm64; do
    checksum="$(awk -v file="node-v$node_version-linux-$architecture.tar.gz" '$2 == file {print $1}' "$metadata/node-checksums.txt")"
    [[ "$checksum" =~ ^[a-f0-9]{64}$ ]]
    printf -- '- Node linux-%s SHA256: `%s`\n' "$architecture" "$checksum"
  done
} >> "$GITHUB_STEP_SUMMARY"

for tool in "$@"; do
  case "$tool" in
    bun)
      bun_version="$(image_version oven/bun:slim 'oven/bun:{v}-slim' "$label_version | rtrimstr(\"-slim\")")"
      printf 'bun_version=%s\n' "$bun_version" >> "$GITHUB_OUTPUT"
      printf '\nBun: `%s` (oven/bun:slim image)\n' "$bun_version" >> "$GITHUB_STEP_SUMMARY"
      ;;
    corepack)
      npm view corepack@latest version dist.integrity --json > "$metadata/corepack.json"
      corepack_version="$(jq -er .version "$metadata/corepack.json")"
      [[ "$corepack_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
      integrity="$(jq -er '."dist.integrity" | select(startswith("sha512-"))' "$metadata/corepack.json")"
      printf 'corepack_version=%s\n' "$corepack_version" >> "$GITHUB_OUTPUT"
      printf '\nCorepack: `%s`, npm integrity: `%s`\n' "$corepack_version" "$integrity" >> "$GITHUB_STEP_SUMMARY"
      ;;
    uv)
      uv_version="$(image_version ghcr.io/astral-sh/uv:latest 'ghcr.io/astral-sh/uv:{v}' "$label_version")"
      printf 'uv_version=%s\n' "$uv_version" >> "$GITHUB_OUTPUT"
      printf '\nuv: `%s` (ghcr.io/astral-sh/uv:latest image)\n' "$uv_version" >> "$GITHUB_STEP_SUMMARY"
      ;;
    go)
      go_version="$(image_version golang:trixie 'golang:{v}-trixie' "$(env_version GOLANG_VERSION)")"
      printf 'go_version=%s\n' "$go_version" >> "$GITHUB_OUTPUT"
      printf '\nGo: `%s` (golang:trixie image)\n' "$go_version" >> "$GITHUB_STEP_SUMMARY"
      ;;
    python)
      python_version="$(image_version python:slim-trixie 'python:{v}-slim-trixie' "$(env_version PYTHON_VERSION)")"
      printf 'python_version=%s\n' "$python_version" >> "$GITHUB_OUTPUT"
      printf '\nPython: `%s` (python:slim-trixie image)\n' "$python_version" >> "$GITHUB_STEP_SUMMARY"
      ;;
    *) printf 'Unsupported toolchain: %s\n' "$tool" >&2; exit 1 ;;
  esac
done
