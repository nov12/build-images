# build-images

AI Coding Agent 和开发环境的容器镜像。CI 每天跟进上游稳定版（`deepseek-harness` 上游尚无正式版，见[镜像标签](#deepseek-harness-镜像标签)），amd64 / arm64 双架构验证通过后发布到 `ghcr.io/nov12/<镜像>`。

## 一、镜像一览

| 镜像 | 上游 | 用途 | 默认端口 | 首次访问 |
| --- | --- | --- | --- | --- |
| [`t3code`](t3code/compose.sample.yml) | [pingdotgg/t3code](https://github.com/pingdotgg/t3code) | Web 版 Agent 工作台 | `127.0.0.1:3773` | `docker compose exec t3code t3 pair` |
| [`paseo`](paseo/compose.sample.yml) | [getpaseo/paseo](https://github.com/getpaseo/paseo) | Agent 守护进程 + Web UI | `127.0.0.1:6767` | 使用 `PASEO_PASSWORD` 登录 |
| [`paperclip`](paperclip/compose.sample.yml) | [paperclipai/paperclip](https://github.com/paperclipai/paperclip) | Agent 团队编排 | `127.0.0.1:3100` | 参照 [`.env.example`](paperclip/.env.example) 设置必填密钥 |
| [`deepseek-harness`](deepseek-harness/compose.sample.yml) | [deepseek-ai/deepseek-harness](https://github.com/deepseek-ai/deepseek-harness) | DeepSeek Agent Web 端 | `127.0.0.1:3080` | `docker compose logs deepseek-harness` 查看登录链接 |
| [`orca`](orca/compose.sample.yml) | [stablyai/orca](https://github.com/stablyai/orca) | Orca 客户端的远程运行时（非 Web UI） | `127.0.0.1:6768` | `docker compose logs orca` 复制 `orca://pair` 链接 |
| [`aionui`](aionui/compose.sample.yml) | [iOfficeAI/AionUi](https://github.com/iOfficeAI/AionUi) | 多 Agent Web UI，维护模式（上游自 v2.2.2 起未再发版），新部署推荐 `t3code` 或 `paseo` | `127.0.0.1:25808` | `docker compose logs aionui` 查看初始账号 |
| [`dev-ssh`](dev-ssh/compose.sample.yml) | — | SSH 开发机（Node、Task 和基础开发工具），Go、Python 等只读使用共享工具目录 | `2222` | 设置 `PUBLIC_KEY` 后 `ssh -p 2222 apple@主机` |
| [`tool-manager`](tool-manager/compose.sample.yml) | — | 集中安装、更新、校验和清理共享的 Agent CLI 与开发工具，常驻并按周期自动更新 | — | `docker compose up -d`；单次命令用 `docker compose run --rm tool-manager list` |
| [`dev-go`](dev-go/compose.sample.yml) | — | SSH 开发机（Go、Python、Node、Task），维护模式，新部署推荐 `dev-ssh` + `tool-manager` | `2222` | 设置 `PUBLIC_KEY` 后 `ssh -p 2222 apple@主机` |

## 二、快速开始

```bash
mkdir t3code && cd t3code
curl -fsSLO https://raw.githubusercontent.com/nov12/build-images/main/t3code/compose.sample.yml
mv compose.sample.yml compose.yml
docker compose up -d
```

- 示例中**未注释的项可直接使用**，注释项按需开启；必填项缺失时 `docker compose` 会直接报错提示。
- 容器默认以 `666:666` 运行，可用 `PUID` / `PGID` 修改，挂载目录需该用户可写。
- Agent CLI、开发工具和 Python 包通过 `AGENT_CLIS`、`EXTRA_TOOLS`、`PYTHON_PACKAGES` 在启动时按需安装，并随 home 卷持久化。详见[公共初始化脚本](docs/common.md)。
- 多个容器共享同一份 Agent CLI 和工具链时，由常驻的 `tool-manager` 维护并定时更新共享目录，其他容器以只读角色使用，无需重启即可用上新版本，见[共享工具目录](docs/common.md#六共享工具目录tool-manager)。
- 宿主机无法直连 npm / GitHub / 模型 API 时再配置代理，见[出站代理](docs/common.md#七出站代理)。

### deepseek-harness 镜像标签

| 标签 | 内容 |
| --- | --- |
| `latest` | 版本号最高的上游发布，含 alpha |
| `rc` | 版本号最高的 rc，不含 alpha |
| `dsh-<版本>` | 固定版本，如 `dsh-0.4.0-rc.1` |

`latest` 和 `rc` 指向同一版本时内容相同。从 `latest` 换到 `rc` 可能降级，请先备份 home 卷。

## 三、网络与安全默认值

- Web 端口默认只绑定宿主机 `127.0.0.1`。局域网访问时设置 `<镜像>_BIND_IP`（`T3CODE_BIND_IP`、`PASEO_BIND_IP`、`AIONUI_BIND_IP`、`PAPERCLIP_BIND_IP`、`DSH_BIND_IP`、`ORCA_BIND_IP`）。
- 远程访问使用 HTTPS 反向代理，需保留 `Host` 头并转发 WebSocket。
- Orca 是供客户端配对的运行时服务，配对链接即凭据，只通过 Tailscale 或 SSH 隧道访问，不要暴露公网。
- Paperclip 公网部署（HTTPS + 外部 PostgreSQL）使用 [`compose.public.sample.yml`](paperclip/compose.public.sample.yml)。

## 四、相对上游的调整

| 镜像 | 调整 |
| --- | --- |
| `t3code` | 构建期移除 PostHog 遥测、匿名设备标识和 T3 Connect / Axiom 追踪；自动发现 `agy`（Antigravity）CLI；启动日志默认不打印配对令牌（`T3CODE_PRINT_STARTUP_PAIRING=1` 恢复） |
| `paseo` | 默认 OpenAI 登录路径未认证时提示登录，保留设置入口；后台探测确认登出后撤销可用状态，普通探测故障仍保留模型缓存。API key、自定义 provider 和 profile 保持上游行为。临时补丁固定审阅版本 `0.23.2`，升级或源码失配时阻止构建 |
| `paperclip` | Codex、Claude、OpenCode、Copilot 等原生 Provider 改为按需下载到持久缓存；HTTP 内网访问时补齐浏览器 `crypto.randomUUID` / `subtle.digest` |
| `aionui` | 托管 Node 运行时软链接到镜像内置 Node，不重复下载 |
| `deepseek-harness` | `DSH_TOKEN` 固定 Web 登录令牌；支持 `DSH_PUBLIC_URL`、`DSH_TRUSTED_HOSTS` 和插件路由回环，适配反向代理；目录选择器起点为 `/workspace` |
| `orca` | 使用校验过的上游无头服务端 `orca-server-linux`；默认禁用遥测；`ORCA_PAIRING_ADDRESS` 设置配对链接中的回连地址 |

<details>
<summary>T3 Code 远程配对</summary>

通过 HTTPS 反向代理访问时，用实际地址生成配对链接：

```bash
docker compose exec t3code t3 auth pairing create --base-url https://t3.example.com
```

</details>
