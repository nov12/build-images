#!/usr/bin/env bash

source "${BASH_SOURCE[0]%/*}/extra-tools/paths.sh"
source "${BASH_SOURCE[0]%/*}/python.sh"
source "${BASH_SOURCE[0]%/*}/extra-tools/existing.sh"
source "${BASH_SOURCE[0]%/*}/extra-tools/releases.sh"
source "${BASH_SOURCE[0]%/*}/extra-tools/tracks.sh"
source "${BASH_SOURCE[0]%/*}/extra-tools/go.sh"
source "${BASH_SOURCE[0]%/*}/extra-tools/dotnet.sh"
source "${BASH_SOURCE[0]%/*}/extra-tools/python.sh"
source "${BASH_SOURCE[0]%/*}/extra-tools/rust.sh"
source "${BASH_SOURCE[0]%/*}/extra-tools/node.sh"
source "${BASH_SOURCE[0]%/*}/extra-tools/javascript.sh"
source "${BASH_SOURCE[0]%/*}/extra-tools/java.sh"
source "${BASH_SOURCE[0]%/*}/extra-tools/uv.sh"

extra_tools_log() {
  printf '[extra-tools] %s\n' "$*" >&2
}

extra_tools_enabled() {
  local profile
  profile="$(extra_tools_profile_directory)" || return
  local tools="${EXTRA_TOOLS:-}" packages="${PYTHON_PACKAGES:-}"
  tools="${tools//[[:space:]]/}"
  packages="${packages//[[:space:]]/}"
  [[ -n "$tools" && "$tools" != none ]] || [[ -n "$packages" && "$packages" != none ]] ||
    [[ -d "$profile/bin" || -f "$profile/extra-tools-state.json" ]]
}

extra_tools_parse_list() {
  local value="$1" character quote='' item='' depth=0 index
  local -n output="$2"
  output=()
  for ((index = 0; index < ${#value}; index++)); do
    character="${value:index:1}"
    if [[ -n "$quote" ]]; then
      if [[ "$character" == "$quote" ]]; then
        quote=''
      elif [[ "$character" == "\\" && "${value:index+1:1}" == "$quote" ]]; then
        index=$((index + 1))
        item+="${value:index:1}"
      else
        item+="$character"
      fi
    else
      case "$character" in
        "'" | '"') quote="$character" ;;
        '[') depth=$((depth + 1)); item+="$character" ;;
        ']') depth=$((depth - 1)); ((depth >= 0)) || return 1; item+="$character" ;;
        ',' | [[:space:]])
          if ((depth == 0)); then
            if [[ -n "$item" ]]; then output+=("$item"); item=''; fi
          else
            item+="$character"
          fi ;;
        *) item+="$character" ;;
      esac
    fi
  done
  [[ -z "$quote" && "$depth" == 0 ]] || return 1
  if [[ -n "$item" ]]; then output+=("$item"); fi
  if [[ "${#output[@]}" == 1 && "${output[0]}" == none ]]; then output=(); fi
}

extra_tools_curl() {
  local url="$1" destination="$2" retries="$3" connect_timeout="$4" max_time="$5"
  local errors status
  if errors="$(curl -fsSL --proto '=https' --proto-redir '=https' \
    --retry "$retries" --retry-all-errors --connect-timeout "$connect_timeout" --max-time "$max_time" \
    --output "$destination" -- "$url" 2>&1)"; then
    return 0
  else
    status=$?
  fi
  extra_tools_log "download failed ($url): ${errors##*$'\n'}"
  return "$status"
}

# Write to a file so curl can discard any partial response before retrying.
extra_tools_fetch() (
  local response
  response="$(mktemp -- "$EXTRA_TOOLS_INTERNAL_TEMP/fetch.XXXXXXXX")" || return
  trap 'rm -f -- "$response"' EXIT
  extra_tools_curl "$1" "$response" 2 15 45 && cat -- "$response"
)

extra_tools_github_release() {
  local repository="$1" request="$2" prefix="$3" metadata version
  case "$request" in
    latest | stable) extra_tools_fetch "https://api.github.com/repos/$repository/releases/latest" ;;
    *.*.*) extra_tools_fetch "https://api.github.com/repos/$repository/releases/tags/$prefix$request" ;;
    lts | sts) extra_tools_log "$repository does not support $request"; return 1 ;;
    *)
      metadata="$(extra_tools_fetch "https://api.github.com/repos/$repository/git/matching-refs/tags/$prefix$request.")" || return
      version="$(jq -er --arg prefix "refs/tags/$prefix" '
        [.[] | .ref | ltrimstr($prefix) | select(test("^[0-9]+\\.[0-9]+\\.[0-9]+$"))] |
        sort_by(split(".") | map(tonumber)) | last // empty' <<<"$metadata")" || return
      extra_tools_fetch "https://api.github.com/repos/$repository/releases/tags/$prefix$version" ;;
  esac
}

# 网页的 latest 跳转不受 GitHub API 匿名限流影响，CI 和共享出口 IP 下更可靠。
extra_tools_github_latest_tag() {
  local location tag
  if ! location="$(curl -fsSI --proto '=https' --retry 2 --retry-all-errors --connect-timeout 15 --max-time 45 \
    -o /dev/null -w '%{redirect_url}' -- "https://github.com/$1/releases/latest" 2>&1)"; then
    extra_tools_log "latest release lookup failed ($1): ${location##*$'\n'}"
    return 1
  fi
  tag="${location##*/releases/tag/}"
  [[ "$location" == "https://github.com/$1/releases/tag/"* && -n "$tag" && "$tag" != */* ]] || {
    extra_tools_log "latest release lookup failed ($1)"
    return 1
  }
  printf '%s\n' "$tag"
}

extra_tools_activate() {
  local target="$1" link="$2" temporary
  temporary="${link}.tmp.${BASHPID}"
  ln -s -- "$target" "$temporary" || return
  if ! mv -Tf -- "$temporary" "$link"; then
    rm -f -- "$temporary"
    return 1
  fi
}

extra_tools_activate_release() {
  local candidate="$1" link="$2"
  # Other containers may still use any previously installed release.
  mkdir -p -- "${link%/*}" || return
  extra_tools_activate "$candidate" "$link"
}

extra_tools_architecture() {
  case "$(uname -sm)" in
    'Linux x86_64') printf 'x64\n' ;;
    'Linux aarch64' | 'Linux arm64') printf 'arm64\n' ;;
    *) extra_tools_log 'Unsupported platform; expected Linux x86_64 or arm64'; return 1 ;;
  esac
}

extra_tools_probe() {
  local name="$1" directory="$2" binary flag=--version
  case "$name" in
    go) binary=bin/go; flag=version ;;
    dotnet) binary=dotnet ;;
    python) binary=bin/python ;;
    rust) binary=bin/rustc ;;
    node) binary=bin/node ;;
    bun) binary=bun ;;
    deno) binary=deno ;;
    java) binary=bin/java; flag=-version ;;
    uv) binary=uv ;;
    *) return 1 ;;
  esac
  timeout 20s "$directory/$binary" "$flag"
}

extra_tools_usable() {
  extra_tools_probe "$1" "$EXTRA_TOOLS_INTERNAL_PROFILE/$1/current" >/dev/null 2>&1
}

extra_tools_download() {
  local url="$1" destination="$2" hash="$3" algorithm="$4"
  [[ "$url" == https://* ]] || return 1
  case "$algorithm" in
    sha256) [[ "$hash" =~ ^[a-fA-F0-9]{64}$ ]] || return 1 ;;
    sha512) [[ "$hash" =~ ^[a-fA-F0-9]{128}$ ]] || return 1 ;;
    *) return 1 ;;
  esac
  extra_tools_curl "$url" "$destination" 3 20 600 || return
  printf '%s  %s\n' "$hash" "$destination" | "${algorithm}sum" --quiet -c -
}

extra_tools_install_archive() (
  local name="$1" version="$2" url="$3" hash="$4" algorithm="$5" strip="$6"
  local directory="$EXTRA_TOOLS_INTERNAL_ROOT/$name/releases" candidate='' archive='' unpacked executable
  trap '[[ -z "$candidate" ]] || rm -rf -- "$candidate"; [[ -z "$archive" ]] || rm -f -- "$archive"' EXIT
  [[ "$version" =~ ^[a-zA-Z0-9][a-zA-Z0-9._+-]*$ ]] || return 1
  mkdir -p -- "$directory" || return
  candidate="$(mktemp -d "$directory/$version.XXXXXXXX")" || return
  common_shared_directory_mode "$candidate" || return
  : >"$candidate/.installing" || return
  archive="$candidate.archive"
  extra_tools_download "$url" "$archive" "$hash" "$algorithm" || return
  case "$name" in
    bun | deno)
      unpacked="$EXTRA_TOOLS_INTERNAL_TEMP/$name-unpacked"
      mkdir -p -- "$unpacked" || return
      unzip -q "$archive" -d "$unpacked" || return
      executable="$(find "$unpacked" -type f -name "$name" -print -quit)"
      [[ -n "$executable" ]] || return 1
      cp -- "$executable" "$candidate/$name" && chmod 755 "$candidate/$name" || return
      if [[ "$name" == bun ]]; then ln -s bun "$candidate/bunx" || return; fi ;;
    rust)
      unpacked="$EXTRA_TOOLS_INTERNAL_TEMP/rust-unpacked"
      mkdir -p -- "$unpacked" || return
      tar -xzf "$archive" -C "$unpacked" --strip-components=1 || return
      bash "$unpacked/install.sh" --prefix="$candidate" --disable-ldconfig \
        --components="rustc,cargo,rust-std-$strip" || return ;;
    *) tar -xzf "$archive" -C "$candidate" --strip-components="$strip" || return ;;
  esac
  extra_tools_probe "$name" "$candidate" >/dev/null || return
  rm -- "$candidate/.installing" || return
  printf '%s\n' "$version" >"$candidate/.version" || return
  extra_tools_activate_release "$candidate" "$EXTRA_TOOLS_INTERNAL_PROFILE/$name/current" || return
  candidate=''
)

extra_tools_publish_commands() {
  local name directory target command wrapper link destination temporary quoted helper pending
  local -a targets=()
  local -A available=()
  helper="$(realpath -- "${BASH_SOURCE[0]%/*}/python-command.sh")" || return
  for name in go dotnet python rust node bun deno java uv; do
    directory="$EXTRA_TOOLS_INTERNAL_PROFILE/$name/current/bin"
    case "$name" in dotnet | bun | deno | uv) directory="$EXTRA_TOOLS_INTERNAL_PROFILE/$name/current" ;; esac
    pending=0 targets=() available=()
    if [[ -d "$directory" ]]; then
      for target in "$directory"/*; do
        if [[ -f "$target" && -x "$target" ]]; then targets+=("$target"); fi
      done
    elif [[ "${TOOLS_ROLE:-local}" == readonly && -L "$EXTRA_TOOLS_INTERNAL_PROFILE/$name/current" ]]; then
      # 只读消费端等待管理端安装：current 是尚未生效的轨道链接，按固定清单生成入口。
      pending=1
      while IFS= read -r command; do targets+=("$directory/$command"); done < <(extra_tools_pending_commands "$name")
    else
      continue
    fi
    for target in "${targets[@]}"; do available[${target##*/}]=1; done
    for wrapper in "$EXTRA_TOOLS_INTERNAL_PROFILE/.commands/$name/"*; do
      command="${wrapper##*/}"
      [[ -z "${available[$command]+x}" ]] || continue
      link="$EXTRA_TOOLS_INTERNAL_PROFILE/bin/$command"
      if [[ "$(readlink -- "$link" 2>/dev/null || true)" == "$wrapper" ]]; then
        rm -f -- "$link" || return
      fi
    done
    for target in "${targets[@]}"; do
      if ((pending == 0)) && extra_tools_shared_role &&
        ! common_path_within "$(readlink -f -- "$target")" "$EXTRA_TOOLS_INTERNAL_ROOT"; then
        extra_tools_log "${target##*/}: target is outside $EXTRA_TOOLS_INTERNAL_ROOT; not published"
        continue
      fi
      command="${target##*/}"
      [[ "$command" =~ ^[a-zA-Z0-9][a-zA-Z0-9._+-]*$ ]] || continue
      wrapper="$EXTRA_TOOLS_INTERNAL_PROFILE/.commands/$name/$command"
      link="$EXTRA_TOOLS_INTERNAL_PROFILE/bin/$command"
      if [[ -e "$link" || -L "$link" ]]; then
        destination="$(readlink -- "$link" 2>/dev/null || true)"
        if [[ "$destination" != "$wrapper" && "$destination" != "$target" ]]; then
          extra_tools_log "$command: existing command belongs to another owner; keeping it"
          continue
        fi
      fi
      mkdir -p -- "${wrapper%/*}" "${link%/*}" || return
      temporary="$wrapper.tmp.$BASHPID"
      quoted="${target//\'/\'\\\'\'}"
      if [[ "$name" == uv && "$command" == uv ]]; then
        printf '#!/usr/bin/env bash\nexec %q uv %q "$@"\n' "$helper" "$target" >"$temporary" || return
      elif [[ "$name" == uv && "$command" == uvx ]]; then
        printf '#!/usr/bin/env bash\nexec %q environment %q "$@"\n' "$helper" "$target" >"$temporary" || return
      elif [[ "$name" == python && -f "$EXTRA_TOOLS_INTERNAL_PROFILE/python/current/pyvenv.cfg" ]]; then
        printf '#!/usr/bin/env bash\nexec %q environment %q "$@"\n' "$helper" "$target" >"$temporary" || return
      else
        printf '#!/bin/sh\nexec '\''%s'\'' "$@"\n' "$quoted" >"$temporary" || return
      fi
      chmod 755 "$temporary" && mv -f -- "$temporary" "$wrapper" || return
      extra_tools_activate "$wrapper" "$link" || return
    done
  done
}

extra_tools_supported() {
  case "$1" in
    go | dotnet | python | rust | node | bun | deno | java | uv) return 0 ;;
    *) return 1 ;;
  esac
}

extra_tools_update_tool() (
  local name="$1" request="$2" state previous version checked now interval due=1 repair_request
  local mode="${TOOLS_INSTALL_MODE:-update}"
  local EXTRA_TOOLS_INTERNAL_VERSION='' EXTRA_TOOLS_INTERNAL_INTERPRETER=''
  local EXTRA_TOOLS_INTERNAL_CURRENT_VERSION EXTRA_TOOLS_INTERNAL_SYSTEM_BINARY='' EXTRA_TOOLS_INTERNAL_SYSTEM_VERSION=''
  local EXTRA_TOOLS_INTERNAL_REQUEST="$request"
  EXTRA_TOOLS_INTERNAL_CURRENT_VERSION="$(extra_tools_version "$name" "$EXTRA_TOOLS_INTERNAL_PROFILE/$name/current/$(extra_tools_relative_binary "$name")" || true)"
  extra_tools_detect_system "$name" || true
  state="$EXTRA_TOOLS_INTERNAL_PROFILE/extra-tools-state.json"
  previous="$(jq --arg name "$name" '.[$name] // {}' "$state" 2>/dev/null || printf '{}')"
  version="$(jq -r '.version // ""' <<<"$previous")" || return
  checked="$(jq -r '.checkedAt // 0' <<<"$previous")" || return
  now="$(date +%s)" || return
  interval="${TOOLS_UPDATE_INTERVAL:-86400}"
  if [[ ! "$interval" =~ ^[0-9]{1,9}$ ]]; then
    extra_tools_log 'Invalid update interval; using 86400 seconds'
    interval=86400
  fi
  interval=$((10#$interval))
  if [[ "$mode" == skip ]]; then interval=0; fi
  if [[ "$(jq -r '.request // ""' <<<"$previous")" == "$request" &&
    "$(jq -r '.mode // "update"' <<<"$previous")" == "$mode" && "$checked" =~ ^[0-9]{1,16}$ ]]; then
    if ((interval == 0 || now - checked / 1000 < interval)); then due=0; fi
  fi
  if [[ "$mode" == overwrite ]]; then due=1; fi
  if ((due == 0)) && [[ -n "$version" && "$EXTRA_TOOLS_INTERNAL_CURRENT_VERSION" == "$version" ]]; then
    if [[ "$name" != python || "${#packages[@]}" == 0 || -f "$EXTRA_TOOLS_INTERNAL_PROFILE/python/current/pyvenv.cfg" ]]; then return 0; fi
  fi
  repair_request="$request"
  if ((due == 0)) && [[ -n "$version" ]]; then repair_request="${version#go}"; fi
  extra_tools_log "$name@$repair_request: checking/installing"
  if [[ "$request" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || ((interval == 0)); then
    extra_tools_try_existing "$name" '' || true
  fi
  if [[ -z "$EXTRA_TOOLS_INTERNAL_VERSION" ]]; then
    if ! "extra_tools_install_$name" "$repair_request" "$version"; then
      EXTRA_TOOLS_INTERNAL_VERSION=''
      extra_tools_try_existing "$name" '' || return
    fi
  fi
  if ! jq -e 'type == "object"' "$state" >/dev/null 2>&1; then
    printf '{}\n' >"$EXTRA_TOOLS_INTERNAL_TEMP/state-base.json" || return
    state="$EXTRA_TOOLS_INTERNAL_TEMP/state-base.json"
  fi
  jq --arg name "$name" --arg request "$request" --arg mode "$mode" --arg version "$EXTRA_TOOLS_INTERNAL_VERSION" \
    --arg interpreter "$EXTRA_TOOLS_INTERNAL_INTERPRETER" --argjson checked "$((now * 1000))" \
    '.[$name] = ({request: $request, mode: $mode, version: $version, checkedAt: $checked} +
      (if $interpreter == "" then {} else {interpreter: $interpreter} end))' \
    "$state" >"$EXTRA_TOOLS_INTERNAL_TEMP/state.json" || return
  mv -f -- "$EXTRA_TOOLS_INTERNAL_TEMP/state.json" "$EXTRA_TOOLS_INTERNAL_PROFILE/extra-tools-state.json" || return
  extra_tools_log "$name: ready ($EXTRA_TOOLS_INTERNAL_VERSION)"
)

extra_tools_install() (
  local EXTRA_TOOLS_INTERNAL_ROOT="$1" EXTRA_TOOLS_INTERNAL_TEMP='' lock_fd specification name request
  local EXTRA_TOOLS_INTERNAL_PROFILE
  local EXTRA_TOOLS_INTERNAL_UV previous_python
  local -a tools=() packages=()
  local -A processed_tools=()
  trap '[[ -z "$EXTRA_TOOLS_INTERNAL_TEMP" ]] || rm -rf -- "$EXTRA_TOOLS_INTERNAL_TEMP"' EXIT
  EXTRA_TOOLS_INTERNAL_ROOT="$(realpath -m -- "$EXTRA_TOOLS_INTERNAL_ROOT")" || return
  EXTRA_TOOLS_INTERNAL_PROFILE="$(extra_tools_profile_directory)" || return
  EXTRA_TOOLS_INTERNAL_PROFILE="$(realpath -m -- "$EXTRA_TOOLS_INTERNAL_PROFILE")" || return
  case "${TOOLS_INSTALL_MODE:-update}" in
    skip | update | overwrite) ;;
    *) extra_tools_log 'TOOLS_INSTALL_MODE must be skip, update or overwrite'; return 1 ;;
  esac
  extra_tools_parse_list "${EXTRA_TOOLS:-}" tools || { extra_tools_log 'Invalid EXTRA_TOOLS list'; return 1; }
  extra_tools_parse_list "${PYTHON_PACKAGES:-}" packages || { extra_tools_log 'Invalid PYTHON_PACKAGES list'; return 1; }
  case "${TOOLS_ROLE:-local}" in
    readonly) extra_tools_log 'The readonly role does not install tools'; return 1 ;;
    manage)
      if ((${#packages[@]})); then
        extra_tools_log 'PYTHON_PACKAGES is ignored by the manage role; package environments belong to each container'
        packages=()
      fi ;;
  esac
  if ((${#tools[@]} || ${#packages[@]})) && ! command -v jq >/dev/null; then
    extra_tools_log 'Installation requires jq'
    return 1
  fi
  [[ "$EXTRA_TOOLS_INTERNAL_PROFILE" != "$EXTRA_TOOLS_INTERNAL_ROOT" &&
    "$EXTRA_TOOLS_INTERNAL_PROFILE" != "$EXTRA_TOOLS_INTERNAL_ROOT/"* ]] || {
    extra_tools_log 'EXTRA_TOOLS_ROOT must not contain the container runtime directory'; return 1;
  }
  mkdir -p -- "$EXTRA_TOOLS_INTERNAL_ROOT" "$EXTRA_TOOLS_INTERNAL_PROFILE" || return
  exec {lock_fd}>"$EXTRA_TOOLS_INTERNAL_ROOT/.extra-tools.lock" || return
  flock --wait 600 "$lock_fd" || return
  EXTRA_TOOLS_INTERNAL_TEMP="$(mktemp -d "$EXTRA_TOOLS_INTERNAL_ROOT/.install.XXXXXXXX")" || return
  if extra_tools_shared_role; then
    # 之前以 local 角色选择的镜像内工具不能继续作为当前版本。
    for name in go dotnet python rust node bun deno java uv; do
      if [[ -L "$EXTRA_TOOLS_INTERNAL_PROFILE/$name/current" ]] &&
        ! extra_tools_release_contained "$EXTRA_TOOLS_INTERNAL_PROFILE/$name/current"; then
        rm -f -- "$EXTRA_TOOLS_INTERNAL_PROFILE/$name/current" || return
      fi
    done
  fi
  previous_python="$(readlink -f -- "$EXTRA_TOOLS_INTERNAL_PROFILE/python/current" 2>/dev/null || true)"
  export UV_PYTHON_INSTALL_DIR="$EXTRA_TOOLS_INTERNAL_ROOT/python-interpreters"
  export UV_CACHE_DIR="$EXTRA_TOOLS_INTERNAL_ROOT/cache/uv"
  # All installer calls use the real uv, without the interactive defaults.
  common_python_environment
  common_python_isolate
  EXTRA_TOOLS_INTERNAL_UV="$(common_uv_binary || true)"
  if [[ -x "$EXTRA_TOOLS_INTERNAL_PROFILE/uv/current/uv" ]]; then EXTRA_TOOLS_INTERNAL_UV="$EXTRA_TOOLS_INTERNAL_PROFILE/uv/current/uv"; fi
  if ((${#packages[@]})); then
    local has_python=0
    for specification in "${tools[@]}"; do
      if [[ "${specification,,}" == python || "${specification,,}" == python@* ]]; then has_python=1; fi
    done
    if ((has_python == 0)); then tools+=(python); fi
  fi
  for specification in "${tools[@]}"; do
    case "${specification,,}" in
      uv | uv@*) tools=("$specification" "${tools[@]}"); break ;;
    esac
  done
  for specification in "${tools[@]}"; do
    specification="${specification,,}"
    name="${specification%%@*}"
    request="${specification#*@}"
    if [[ "$request" == "$specification" ]]; then
      request=latest
      if [[ "$name" == dotnet || "$name" == node || "$name" == java ]]; then request=lts; fi
    fi
    if ! extra_tools_supported "$name" || [[ ! "$request" =~ ^(latest|stable|lts|sts|[0-9]+(\.[0-9]+){0,2})$ ]]; then
      extra_tools_log "$specification: unsupported tool/version; skipping"
      continue
    fi
    case "$request" in
      lts) [[ "$name" == dotnet || "$name" == node || "$name" == java ]] || { extra_tools_log "$name: LTS channel is not supported"; continue; } ;;
      sts) [[ "$name" == dotnet ]] || { extra_tools_log "$name: STS channel is not supported"; continue; } ;;
    esac
    [[ -z "${processed_tools[$name]+x}" ]] || continue
    processed_tools[$name]=1
    extra_tools_update_tool "$name" "$request" || extra_tools_log "$specification: installation failed; keeping available version"
    if [[ "$name" == uv && -x "$EXTRA_TOOLS_INTERNAL_PROFILE/uv/current/uv" ]]; then
      EXTRA_TOOLS_INTERNAL_UV="$EXTRA_TOOLS_INTERNAL_PROFILE/uv/current/uv"
    fi
  done
  if ((${#packages[@]})); then
    if ! extra_tools_require_uv || ! extra_tools_install_python_packages "${packages[@]}"; then
      if [[ -d "$previous_python" ]]; then
        extra_tools_activate_release "$previous_python" "$EXTRA_TOOLS_INTERNAL_PROFILE/python/current" || return
      fi
    fi
  fi
  if [[ "${TOOLS_ROLE:-local}" == manage ]]; then
    extra_tools_refresh_tracks || extra_tools_log 'Track refresh failed; readonly containers keep their current versions'
  fi
  extra_tools_publish_commands
)

# 只读角色：从共享卷选择已安装版本，在本容器生成命令入口；不下载、不加锁、不写共享卷。
# 未列出 EXTRA_TOOLS 时使用共享卷中全部工具，每个工具选最高版本；频道名同样选最高的已装版本。
# 所选版本通过轨道链接，管理端更新后自动切换（见 extra-tools/tracks.sh）。
extra_tools_consume() (
  local EXTRA_TOOLS_INTERNAL_ROOT="$1" EXTRA_TOOLS_INTERNAL_PROFILE EXTRA_TOOLS_INTERNAL_REQUEST
  local specification name request directory version selected
  local -a tools=() packages=()
  local -A requests=()
  EXTRA_TOOLS_INTERNAL_ROOT="$(realpath -m -- "$EXTRA_TOOLS_INTERNAL_ROOT")" || return
  EXTRA_TOOLS_INTERNAL_PROFILE="$(extra_tools_profile_directory)" || return
  EXTRA_TOOLS_INTERNAL_PROFILE="$(realpath -m -- "$EXTRA_TOOLS_INTERNAL_PROFILE")" || return
  extra_tools_parse_list "${EXTRA_TOOLS:-}" tools || { extra_tools_log 'Invalid EXTRA_TOOLS list'; return 1; }
  extra_tools_parse_list "${PYTHON_PACKAGES:-}" packages || { extra_tools_log 'Invalid PYTHON_PACKAGES list'; return 1; }
  if ((${#packages[@]})); then
    extra_tools_log 'PYTHON_PACKAGES is ignored by the readonly role; use uv projects or uv pip install'
  fi
  ! common_path_within "$EXTRA_TOOLS_INTERNAL_PROFILE" "$EXTRA_TOOLS_INTERNAL_ROOT" || {
    extra_tools_log 'EXTRA_TOOLS_ROOT must not contain the container runtime directory'; return 1;
  }
  if [[ ! -d "$EXTRA_TOOLS_INTERNAL_ROOT" ]]; then
    extra_tools_log "ERROR: shared $EXTRA_TOOLS_INTERNAL_ROOT not found; mount the volume managed by tool-manager"
  fi
  mkdir -p -- "$EXTRA_TOOLS_INTERNAL_PROFILE" || return
  if ((${#tools[@]} == 0)); then
    for name in go dotnet python rust node bun deno java uv; do
      if [[ -d "$EXTRA_TOOLS_INTERNAL_ROOT/$name/releases" ]]; then requests[$name]=latest; fi
    done
  fi
  for specification in "${tools[@]}"; do
    specification="${specification,,}"
    name="${specification%%@*}"
    request="${specification#*@}"
    [[ "$request" != "$specification" ]] || request=latest
    if ! extra_tools_supported "$name" || [[ ! "$request" =~ ^(latest|stable|lts|sts|[0-9]+(\.[0-9]+){0,2})$ ]]; then
      extra_tools_log "$specification: unsupported tool/version; skipping"
      continue
    fi
    [[ -n "${requests[$name]+x}" ]] || requests[$name]="$request"
  done
  for name in go dotnet python rust node bun deno java uv; do
    selected='' version=''
    if [[ -n "${requests[$name]+x}" ]]; then
      EXTRA_TOOLS_INTERNAL_REQUEST="${requests[$name]}"
      while IFS=$'\t' read -r version directory; do
        if extra_tools_probe "$name" "$directory" >/dev/null 2>&1; then selected="$directory"; break; fi
      done < <(extra_tools_cached_releases "$name")
      extra_tools_use_track "$name" "${requests[$name]}" "$version" "$selected" || return
    else
      extra_tools_unpublish "$name" || return
    fi
  done
  extra_tools_publish_commands
)

extra_tools_initialize() {
  local root profile role
  role="$(tools_role)" || return
  if [[ "$role" != readonly ]]; then extra_tools_enabled || return 0; fi
  root="$(extra_tools_root)" || return
  profile="$(extra_tools_profile_directory)" || return
  profile="$(realpath -m -- "$profile")" || return
  export EXTRA_TOOLS_ROOT="$root"
  if [[ "$role" == readonly ]]; then
    extra_tools_consume "$root" || extra_tools_log 'Cannot use shared tools; continuing'
  else
    extra_tools_install "$root" || extra_tools_log 'Initialization failed; using available tools'
  fi
  if [[ -d "$profile/bin" && ":$PATH:" != *":$profile/bin:"* ]]; then export PATH="$profile/bin:$PATH"; fi
  return 0
}

extra_tools_list() (
  local EXTRA_TOOLS_INTERNAL_ROOT name version directory state link
  local -A tracks=()
  EXTRA_TOOLS_INTERNAL_ROOT="$(realpath -m -- "$1")" || return
  for name in go dotnet python rust node bun deno java uv; do
    [[ -d "$EXTRA_TOOLS_INTERNAL_ROOT/$name/releases" ]] || continue
    printf '%s\n' "$name"
    tracks=()
    while IFS= read -r link; do
      [[ -L "$link" ]] || continue
      directory="$(readlink -- "$link")"
      tracks[${directory##*/}]+="${tracks[${directory##*/}]:+ }${link##*/}"
    done < <(printf '%s\n' "$EXTRA_TOOLS_INTERNAL_ROOT/$name/tracks/"* | sort -V)
    while IFS=$'\t' read -r version directory state; do
      printf '    %-20s %s%s%s\n' "$version" "${directory#"$EXTRA_TOOLS_INTERNAL_ROOT/"}" "${state:+  [$state]}" \
        "${tracks[${directory##*/}]:+  <- tracks: ${tracks[${directory##*/}]}}"
    done < <(extra_tools_release_records "$name")
  done
)

# 校验：已完成的版本都位于共享卷内且可运行；EXTRA_TOOLS 所选工具都有可用版本。
extra_tools_verify() (
  local EXTRA_TOOLS_INTERNAL_ROOT EXTRA_TOOLS_INTERNAL_REQUEST failed=0 found name request specification
  local version directory state
  local -a tools=()
  EXTRA_TOOLS_INTERNAL_ROOT="$(realpath -m -- "$1")" || return
  for name in go dotnet python rust node bun deno java uv; do
    while IFS=$'\t' read -r version directory state; do
      case "$state" in
        installing) continue ;;
        outside)
          extra_tools_log "verify: ${directory#"$EXTRA_TOOLS_INTERNAL_ROOT/"} links outside $EXTRA_TOOLS_INTERNAL_ROOT"
          failed=1; continue ;;
      esac
      if ! extra_tools_probe "$name" "$directory" >/dev/null 2>&1; then
        extra_tools_log "verify: ${directory#"$EXTRA_TOOLS_INTERNAL_ROOT/"} ($version) does not run"
        failed=1
      fi
    done < <(extra_tools_release_records "$name")
    for link in "$EXTRA_TOOLS_INTERNAL_ROOT/$name/tracks/"*; do
      if [[ -L "$link" && ! -e "$link" ]]; then
        extra_tools_log "verify: $name/tracks/${link##*/} is broken; run tool-manager update to refresh tracks"
        failed=1
      fi
    done
  done
  extra_tools_parse_list "${EXTRA_TOOLS:-}" tools || { extra_tools_log 'Invalid EXTRA_TOOLS list'; return 1; }
  for specification in "${tools[@]}"; do
    specification="${specification,,}"
    name="${specification%%@*}"
    request="${specification#*@}"
    [[ "$request" != "$specification" ]] || request=latest
    extra_tools_supported "$name" || continue
    EXTRA_TOOLS_INTERNAL_REQUEST="$request" found=0
    while IFS=$'\t' read -r version directory; do
      if extra_tools_release_contained "$directory" && extra_tools_probe "$name" "$directory" >/dev/null 2>&1; then
        found=1
        break
      fi
    done < <(extra_tools_cached_releases "$name")
    if ((found == 0)); then
      extra_tools_log "verify: $specification is selected but has no usable release"
      failed=1
    fi
  done
  return "$failed"
)

# 清理旧版本：每个工具按版本从新到旧保留 keep 个，链接到卷外的版本和中断残留总是清理。
# EXTRA_TOOLS_PRUNE_SCOPE=minor（常驻模式的自动清理）改为每个次版本各保留 keep 个，
# 并保留管理端当前选择的版本，避免固定的旧补丁版本被反复删除和重装。
# 未指定工具时跳过 python：各容器的虚拟环境引用共享解释器，管理端看不到这些引用。
extra_tools_prune() (
  local EXTRA_TOOLS_INTERNAL_ROOT="$1" keep="$2" dry_run="$3" lock_fd name version directory state
  local action=removing interpreter interpreters link target scope="${EXTRA_TOOLS_PRUNE_SCOPE:-all}" series current
  shift 3
  local -a names=("$@") removed=()
  local -A referenced=() kept=()
  [[ "$keep" =~ ^[1-9][0-9]{0,3}$ ]] || { extra_tools_log 'prune: keep must be a positive integer'; return 1; }
  EXTRA_TOOLS_INTERNAL_ROOT="$(realpath -m -- "$EXTRA_TOOLS_INTERNAL_ROOT")" || return
  [[ -d "$EXTRA_TOOLS_INTERNAL_ROOT" ]] || return 0
  if [[ "$dry_run" == 1 ]]; then action='would remove'; fi
  exec {lock_fd}>"$EXTRA_TOOLS_INTERNAL_ROOT/.extra-tools.lock" || return
  flock -n "$lock_fd" || { extra_tools_log 'prune: another installation is running'; return 1; }
  if ((${#names[@]} == 0)); then
    names=(go dotnet rust node bun deno java uv)
    if [[ -d "$EXTRA_TOOLS_INTERNAL_ROOT/python/releases" ]]; then
      extra_tools_log 'prune: python skipped; name it explicitly after checking container environments'
    fi
  fi
  interpreters="$EXTRA_TOOLS_INTERNAL_ROOT/python-interpreters"
  for name in "${names[@]}"; do
    extra_tools_supported "$name" || { extra_tools_log "prune: unsupported tool $name"; continue; }
    kept=() series=all current=''
    if [[ "$scope" == minor ]]; then
      current="$(readlink -f -- "$(extra_tools_profile_directory)/$name/current" 2>/dev/null || true)"
    fi
    while IFS=$'\t' read -r version directory state; do
      if [[ "$scope" == minor ]]; then
        series="$(extra_tools_numeric_version "$version")"
        if [[ "$series" =~ ^([0-9]+\.[0-9]+)\. ]]; then series="${BASH_REMATCH[1]}"; fi
      fi
      if [[ -z "$state" ]] && { ((${kept[$series]:-0} < keep)) || [[ "$directory" == "$current" ]]; }; then
        kept[$series]=$((${kept[$series]:-0} + 1))
        continue
      fi
      extra_tools_log "prune: $action ${directory#"$EXTRA_TOOLS_INTERNAL_ROOT/"} ($version${state:+, $state})"
      [[ "$dry_run" == 1 ]] && continue
      if [[ "$name" == python ]]; then
        interpreter="$(readlink -f -- "$directory/bin/python" 2>/dev/null || true)"
        if [[ "$interpreter" == "$interpreters/"* ]]; then
          interpreter="${interpreter#"$interpreters/"}"
          removed+=("$interpreters/${interpreter%%/*}")
        fi
      fi
      rm -rf -- "$directory" || return
    done < <(extra_tools_release_records "$name")
  done
  # 只删除本次清理的版本所用、且不再被剩余版本引用的 uv 解释器。
  if ((${#removed[@]})); then
    for directory in "$EXTRA_TOOLS_INTERNAL_ROOT/python/releases/"*; do
      interpreter="$(readlink -f -- "$directory/bin/python" 2>/dev/null || true)"
      [[ "$interpreter" == "$interpreters/"* ]] || continue
      interpreter="${interpreter#"$interpreters/"}"
      referenced[$interpreters/${interpreter%%/*}]=1
    done
    for directory in "${removed[@]}"; do
      [[ -z "${referenced[$directory]+x}" && -d "$directory" && ! -L "$directory" ]] || continue
      extra_tools_log "prune: removing ${directory#"$EXTRA_TOOLS_INTERNAL_ROOT/"}"
      rm -rf -- "$directory" || return
    done
    # uv 的次版本链接（如 cpython-3.13-linux-x86_64-gnu）改指同一次版本的最高补丁版本，没有则删除。
    for link in "$interpreters"/*; do
      [[ -L "$link" && ! -e "$link" ]] || continue
      target=''
      if [[ "${link##*/}" =~ ^([a-z]+-[0-9]+\.[0-9]+)(-.+)$ ]]; then
        target="$(find "$interpreters" -mindepth 1 -maxdepth 1 -type d \
          -name "${BASH_REMATCH[1]}.*${BASH_REMATCH[2]}" ! -name '*+*' -printf '%f\n' | sort -V | tail -n 1)"
      fi
      if [[ -n "$target" ]]; then
        extra_tools_activate "$interpreters/$target" "$link" || return
      else
        rm -f -- "$link" || return
      fi
    done
  fi
  for directory in "$EXTRA_TOOLS_INTERNAL_ROOT"/.install.*; do
    [[ -d "$directory" ]] || continue
    extra_tools_log "prune: $action ${directory#"$EXTRA_TOOLS_INTERNAL_ROOT/"}"
    [[ "$dry_run" == 1 ]] || rm -rf -- "$directory" || return
  done
  # 重算轨道：指向已删除版本的轨道随之移除，其余轨道改指保留下来的最高版本。
  [[ "$dry_run" == 1 ]] || extra_tools_refresh_tracks
)
