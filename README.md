# build-images

## 一、文档

1. [公共初始化脚本](docs/common.md)：运行用户、Agent CLI 和可选开发工具的配置说明。

## 二、镜像相对上游的主要调整

1. **DeepSeek Harness (`deepseek-harness`)**：
   - 支持通过 `DSH_TOKEN` 固定 Web 登录 Token（留空时每次启动随机生成）。
   - 适配容器网络与反向代理访问（支持 `DSH_PUBLIC_URL`、`DSH_TRUSTED_HOSTS` 与插件路由回环兼容），目录选择器默认起点为 `/workspace`。
2. **T3 Code (`t3code`)**：
   - 构建期移除产品遥测（PostHog、匿名设备标识）与 T3 Connect / Axiom 追踪上报。
   - 兼容自动发现 `agy`（Antigravity）CLI。
   - 容器启动时默认提示按需配对。可用 `docker compose exec t3code t3 auth pairing create --base-url http://127.0.0.1:3773` 生成本机配对链接。远程访问时用转发 WebSocket 的 HTTPS 反向代理，并将 `--base-url` 设为实际的 HTTPS 地址。设置 `T3CODE_PRINT_STARTUP_PAIRING=1` 可恢复开机打印配对令牌。
3. **Paperclip (`paperclip`)**：
   - 原生 Provider（Codex、Claude、OpenCode、Copilot）改为按需下载到持久缓存；补齐 HTTP 内网访问下的浏览器 `crypto.randomUUID` / `subtle.digest` 回退。
4. **AionUi (`aionui`)**：
   - 托管 Node 运行时目录以软链接复用镜像内置 Node，不重复下载。

5. **Orca (`orca`)**：
   - 使用上游无头服务端发行包 `orca-server-linux`（经 `orca-server-sha256sums.txt` 校验），以 `orca-ide serve` 运行远程运行时。
   - 构建期默认禁用产品遥测（`ORCA_TELEMETRY_DISABLED=1`）；配对地址通过 `ORCA_PAIRING_ADDRESS` 注入 `--pairing-address`，配对链接见容器日志。

T3 Code、AionUi、Paseo 和 Paperclip 的 Compose 示例默认将 Web 端口发布到宿主机的 `127.0.0.1`。现有部署重新使用示例时，可以分别通过 `T3CODE_BIND_IP`、`AIONUI_BIND_IP`、`PASEO_BIND_IP`、`PAPERCLIP_BIND_IP` 设置宿主机监听地址。Orca 的 Compose 示例同样默认绑定 `127.0.0.1`（`ORCA_BIND_IP`），但它是供客户端配对的运行时服务而非 Web UI，远端访问请走 Tailscale 或认证隧道，不要直接暴露公网。
