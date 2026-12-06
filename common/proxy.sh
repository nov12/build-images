#!/usr/bin/env bash

# 让 HTTP(S)_PROXY 对容器内所有下载器和 Node 服务生效；未设置代理时不做任何改动。
common_proxy_environment() {
  local name lower entry bypass

  # curl 只读小写 http_proxy，部分工具只读大写；补齐缺失的一种写法，不覆盖已有值。
  for name in HTTP_PROXY HTTPS_PROXY ALL_PROXY NO_PROXY; do
    lower="${name,,}"
    if [[ -n "${!name:-}" && -z "${!lower:-}" ]]; then
      export "$lower=${!name}"
    elif [[ -n "${!lower:-}" && -z "${!name:-}" ]]; then
      export "$name=${!lower}"
    fi
  done

  [[ -n "${HTTP_PROXY:-}${HTTPS_PROXY:-}${ALL_PROXY:-}" ]] || return 0

  # 健康检查、本机配对和插件回环请求不能绕到代理。
  bypass="${NO_PROXY:-}"
  for entry in localhost 127.0.0.1 ::1; do
    [[ ",${bypass// /}," == *",$entry,"* ]] || bypass="${bypass:+$bypass,}$entry"
  done
  export NO_PROXY="$bypass" no_proxy="$bypass"

  # Node 内置 fetch/http 默认忽略代理变量；用户显式设置时保留原值。
  export NODE_USE_ENV_PROXY="${NODE_USE_ENV_PROXY:-1}"
}
