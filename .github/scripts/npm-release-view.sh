#!/usr/bin/env bash
# 等待 npm 上出现 GitHub release 对应的精确版本；上游通常先发 GitHub release，
# 晚十几到二十几分钟才发布同版本到 npm，定时任务正好落在这个窗口里。
# 用法：source 本文件后调用 npm_release_view <包名> <精确版本> <SECONDS 截止值>
# 返回 0 并输出单行 JSON 元数据：版本已就绪
# 返回 3：等待到期仍未出现，调用方自行决定跳过或失败
# 返回 1：查询失败、非"精确版本缺失"的错误、或元数据不合法
npm_release_view() {
  local package="$1" version="$2" deadline="$3"
  local metadata status remaining delay

  while true; do
    if metadata="$(timeout --kill-after=2s 15s npm view "$package@$version" \
        version dist.integrity gitHead --json --prefer-online --fetch-retries=0 \
        --loglevel=silent --logs-max=0 --no-update-notifier)"; then
      jq -ces --arg version "$version" '
        select(length == 1) | .[0]
        | select(type == "object" and .version == $version)
        | select(."dist.integrity" | type == "string" and test("\\Asha512-[A-Za-z0-9+/]{85}[AQgw]==\\z"))
      ' <<< "$metadata" || {
        printf 'Invalid npm metadata for %s@%s\n' "$package" "$version" >&2
        return 1
      }
      return 0
    else
      status=$?
    fi

    # 只等"该精确版本还没发布"，鉴权、网络和其它错误立即失败。
    if (( status != 1 )) || ! jq -es --arg version "$version" '
      length == 1 and .[0].error.code == "E404"
      and .[0].error.summary == ("No match found for version " + $version)
    ' <<< "$metadata" > /dev/null; then
      printf 'npm lookup failed for %s@%s (exit %s)\n%s\n' \
        "$package" "$version" "$status" "$metadata" >&2
      return 1
    fi

    remaining=$((deadline - SECONDS))
    (( remaining > 0 )) || return 3
    delay=30
    (( remaining >= delay )) || delay=$remaining
    printf 'Waiting %ss for %s@%s on npm\n' "$delay" "$package" "$version" >&2
    sleep "$delay" || return 1
  done
}
