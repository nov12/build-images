#!/usr/bin/env bash

# 移除某个工具在本容器的版本选择和命令入口。
extra_tools_unpublish() (
  local name="$1" link
  for link in "$EXTRA_TOOLS_INTERNAL_PROFILE/bin/"*; do
    [[ -L "$link" && "$(readlink -- "$link")" == "$EXTRA_TOOLS_INTERNAL_PROFILE/.commands/$name/"* ]] || continue
    rm -f -- "$link" || return
  done
  rm -rf -- "$EXTRA_TOOLS_INTERNAL_PROFILE/.commands/$name" "$EXTRA_TOOLS_INTERNAL_PROFILE/$name/current"
)

# 输出全部版本目录（版本、目录、状态），按版本从新到旧，同一版本最近安装的在前。
# 状态为空表示可用；installing 为安装中或中断残留；outside 表示链接到共享卷外。
extra_tools_release_records() (
  local name="$1" directory version state
  for directory in "$EXTRA_TOOLS_INTERNAL_ROOT/$name/releases/"*; do
    [[ -d "$directory" ]] || continue
    state='' version=''
    if [[ -e "$directory/.installing" ]]; then
      state=installing
    elif ! extra_tools_release_contained "$directory"; then
      state=outside
    fi
    if [[ -f "$directory/.version" ]]; then read -r version <"$directory/.version" || true; fi
    if [[ -z "$version" && -z "$state" ]]; then
      version="$(extra_tools_version "$name" "$directory/$(extra_tools_relative_binary "$name")" || true)"
    fi
    printf '%s\t%s\t%s\t%s\n' "${version:-unknown}" "$(stat -c %Y -- "$directory")" "$directory" "$state"
  done | sort -t $'\t' -k1,1Vr -k2,2nr | cut -f1,3,4
)
