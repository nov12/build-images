# 公共初始化脚本

准备运行用户身份，统一安装和更新 Agent CLI、可选开发工具；具体服务由入口启动。

## 一、接入镜像

1. 构建上下文使用仓库根目录，复制整个 `common/`：

   ```dockerfile
   COPY --chmod=755 common/ /usr/local/lib/container-common/
   COPY common/profile.sh /etc/profile.d/container-common.sh
   ```

2. 在自己的 Bash 入口中引入：

   ```bash
   source /usr/local/lib/container-common/init.sh
   common_initialize
   exec "$@"
   ```

没有私有入口时，直接用 `/usr/local/lib/container-common/entrypoint.sh`；仅需降权后台更新时调用 `common_run_updates`。
`source` 只定义函数，不启动进程。初始化先检查 CLI，再启动一个 CLI 定时任务；额外工具只在启动时检查，不阻塞 CLI 定时更新。

## 二、运行用户

镜像默认普通用户的 UID/GID 统一为 `666:666`，Compose 可通过 `user` 指定其他数字 UID/GID。`user.sh` 按实际运行身份准备用户记录，供 SSH、Git 和 Node 查询；它使用 `libnss-wrapper`，不修改系统用户表或挂载目录属主，同一用户的 `docker exec` 也可使用这些记录。接入镜像时需安装该库，并按现有 Dockerfile 设置 NSS 环境变量。

挂载目录需要允许所指定的用户访问；只读根文件系统需要给 `/tmp` 提供可写空间。SSH 服务由 root 启动时创建默认 `666:666` 的登录账户；以数字用户启动时使用公钥登录，系统密码和 sudo 需要 root 初始化。`dev-ssh` 只以数字用户运行，以 root 启动会直接报错。若系统不允许非特权进程监听 22 端口，可设置 `SSH_LISTEN_PORT` 并相应调整端口映射。

## 三、选择安装内容

| 环境变量 | 默认值 | 用法 |
| --- | --- | --- |
| `AGENT_CLIS` | `codex,claude,opencode` | 如 `codex@0.166.0,claude@2.1.317`；`all` 安装全部支持的 CLI；空值或 `none` 不安装、不更新 |
| `EXTRA_TOOLS` | 空 | 如 `go@1.26,rust,node@24,python@3.13`；空值或 `none` 不安装新工具 |
| `PYTHON_PACKAGES` | 空 | 如 `requests,ruff`；自动启用 Python，在独立虚拟环境安装 |

- CLI：`codex`、`claude`、`opencode`、`gemini`、`qwen`、`kimi`、`copilot`、`pi`、`cline`、`amp`、`agy`（Antigravity）、`grok`（Grok Build，xAI 官方 CLI）、`cursor-agent`（Cursor Agent CLI，Cursor 更名 Grok Build 后仍单独发布）、`omp`（oh-my-pi）、`dsh`（DeepSeek Harness CLI）、`droid`（Factory）、`codebuddy`（腾讯 CodeBuddy Code）、`crush`（Charm）、`goose`；`all` 包含全部十九项，体积较大（Cursor Agent CLI 解压后约 500 MB，omp、grok 各约 200–330 MB），建议按需列出。`agy` 目前不支持指定版本；`grok`、`cursor-agent`、`omp`、`goose` 只支持完整版本（如 `goose@1.64.0`、`cursor-agent@2026.12.15-99da7c2`），不支持主/次版本范围。
- 开发工具：`go`、`dotnet`、`python`、`uv`、`rust`、`node`（npm/npx）、`bun`（bunx）、`deno`、`java`（Temurin JDK）。Node、.NET、Java 默认 LTS，其余默认稳定版。
- CLI 和开发工具统一使用 `名称@版本`：完整版本固定不追新版，主版本或次版本选择该范围内的最新稳定版；未指定则按默认频道。重复名称只处理第一项。
- Python 包的范围若含逗号，保留内层引号，例如 `PYTHON_PACKAGES='"requests>=2,<3",ruff'`。未启用的已有缓存不会被卸载。

## 四、已有安装：跳过、更新或覆盖

分别设置 `CLI_INSTALL_MODE` 和 `TOOLS_INSTALL_MODE`，默认都是 `update`：

| 模式 | Agent CLI | 开发工具 |
| --- | --- | --- |
| `skip` | 已有可用且符合所选版本就复用，不查询新版、不定时升级；缺失或版本不符仍安装 | 已有工具就复用，数字版本须匹配；缺失或版本不符仍安装 |
| `update` | 查询所选范围的最新版，已有合适版本就复用；固定完整版本满足时直接跳过 | 按检查间隔解析目标版本，按需安装；固定完整版本满足时直接复用 |
| `overwrite` | 每次检查重新安装所选版本，未指定则最新版 | 忽略检查间隔，按目标版本重新部署工具环境 |

Python 包也使用 `TOOLS_INSTALL_MODE`：`skip` / `update` 只安装缺失或不满足要求的包，`overwrite` 重装所选包；不操作系统 Python。

**覆盖只作用于 common 管理的安装，不改系统文件。** 系统已有工具可以复用；新安装进入下方目录。CLI 运行中会推迟替换（`manage` 角色直接原子切换，见第六节），安装失败保留可用旧版。`agy` 使用官方安装器和自带更新命令；`grok`、`cursor-agent`、`omp`、`goose` 直接下载官方发布包（Grok 取自 `x.ai/cli` 的 stable 频道，Cursor 下载地址取自 `cursor.com/install`，omp 和 Goose 取自 GitHub 发布页，omp 按发布方的 SHA256SUMS 校验），与 npm CLI 一样按版本目录安装和原子切换。omp 的 npm 包需要 Bun 运行，因此改用独立程序。`goose`、`grok`、`dsh` 与常见工具重名（pressly/goose、正则工具 grok、Debian 的 Dancer's shell），只复用 `AGENT_CLI_ROOT` 内的安装，不采纳系统中的同名命令。

## 五、检查时间与安装目录

| 环境变量 | 默认值 | 含义 |
| --- | --- | --- |
| `CLI_UPDATE_INTERVAL` | `86400` 秒 | 启动检查一次，再按周期检查；`0` 仅关闭定时检查，不跳过启动检查 |
| `TOOLS_UPDATE_INTERVAL` | `86400` 秒 | 只在启动时判断是否到期；`0` 复用已有合适版本，缺失或版本不符仍安装；`overwrite` 不受此间隔限制 |
| `AGENT_CLI_ROOT` | `$HOME/agent-cli` | Agent CLI 安装根目录 |
| `EXTRA_TOOLS_ROOT` | `$HOME/extra-tools` | 可共享的工具版本库，包含 Python 解释器和 uv 程序 |
| `PYTHON_PACKAGES_ROOT` | `$HOME/pythonlib` | 普通 pip 和 `uv pip install` 的共享包目录 |
| `UV_ENVIRONMENTS_ROOT` | `$HOME/uvenvs` | uv 项目、工具及 `PYTHON_PACKAGES` 的隔离环境存储根目录 |

常规 CLI 沿用 npm 安装（`agy`、`grok`、`cursor-agent`、`omp`、`goose` 使用官方安装器或发布包），Go/.NET 等沿用官方发布包，Python 沿用 uv；不引入其他版本管理器。两类安装各用自己的锁和状态，不清理应用缓存。

四个目录均需当前用户可写。默认路径根据实际 `$HOME` 生成：多数镜像为 `/home/node`，`dev-go` 则使用登录用户的 home。不要在 Compose 中直接写 `$HOME/xxx`，因为 Compose 会使用宿主机的环境变量展开；需要自定义时填写明确的容器内路径。

示例 Compose 默认只挂载 home，工具、包和环境随 home 卷持久化；无需额外挂载这四个子目录。容器重建时需继续使用原来的卷；完全没有持久化挂载，或删除 home 卷，仍会丢失数据。需要跨容器共享时，再单独挂载对应子目录。例如只共享工具版本：

```yaml
services:
  app:
    volumes:
      - app-home:/home/node
      - /srv/shared/extra-tools:/home/node/extra-tools

volumes:
  app-home:
```

也可以分别挂载 `/home/node/agent-cli`、`/home/node/pythonlib`、`/home/node/uvenvs`。独立挂载的子目录使用自己的存储，其余内容仍保存在 home 卷中。

### 多容器共享工具版本

把同一个卷挂载到各容器的 `/home/node/extra-tools`，每个容器照常配置自己的 `EXTRA_TOOLS`。例如 A 使用 `go@1.25.3`，B 使用 `go@1.26.1`：两个版本都保存在共享卷中，各自的版本选择和命令入口由容器内部自动维护，无需配置额外目录，互不切换。后续容器请求已经安装的完整版本时直接复用；主版本、次版本和频道仍遵守更新检查设置。

共享目录保留所有成功安装的版本，包括 `overwrite` 之前的版本，不再自动清理，以免删除其他容器正在使用的文件。共享安装锁只串行化安装和更新，不影响工具运行。Python 解释器共享存储，虚拟环境按解释器和 `PYTHON_PACKAGES` 配置缓存；修改包时创建新环境，同一配置可以复用，不修改其他容器已经选择的环境。

同一 Compose 项目中的服务可引用同一个卷；跨项目共享命名卷时，先执行 `docker volume create shared-extra-tools`，再在各项目中配置：

```yaml
services:
  app:
    environment:
      EXTRA_TOOLS: "go@1.26.1,python@3.13"
    volumes:
      - app-home:/home/node
      - extra-tools:/home/node/extra-tools

volumes:
  app-home:
  extra-tools:
    external: true
    name: shared-extra-tools
```

各容器使用相同的挂载路径、兼容的 CPU 架构和系统运行库，并确保运行用户可写该卷。复用镜像自带工具时仍可能保留系统路径软链接；其他镜像会检查工具是否可运行，不可用时另行安装。

以上是各容器都可写共享卷的用法。由一个管理端集中安装、其他容器只读使用时，见[共享工具目录](#六共享工具目录tool-manager)。

Agent CLI 的共享目录仍共用命令入口和更新状态；需要不同 CLI 版本时使用各自的 `AGENT_CLI_ROOT`，不要把开发工具的独立版本选择能力等同于 Agent CLI 的行为。

旧版工具目录为 `/opt/extra-tools` 或 `$HOME/.local/share/extra-tools`，CLI 目录为 `/opt/agent-cli`，部分镜像曾使用 `$HOME/.local` 或 `$HOME/.local/share/agent-cli`。迁移时可以保留旧卷并设置相应的 `*_ROOT`，也可以停用旧容器后将安装目录完整复制到新 home 子目录；不要删除尚未迁移的卷。包含绝对路径的 Python 虚拟环境应按原配置重新生成，不能保证搬动后可用。不要同时在同一卷上运行新旧安装器，因为旧版仍会清理版本。旧的工具共享 `bin/` 和 `current` 不再作为新容器的入口，新入口会根据各容器配置重新生成。

### Python 包与 uv 环境

启动时默认设置 `PIP_TARGET=$PYTHON_PACKAGES_ROOT`，将包目录加入 `PYTHONPATH`，并把其 `bin/` 加入 `PATH`。因此普通 `pip install requests` 和 `python -m pip install requests` 默认写入 `$HOME/pythonlib`；显式 `--target` 或自定义 `PIP_TARGET` 优先。不同 Python 版本、CPU 架构、系统运行库不能无条件共用二进制包；同一目录也不能同时保留同名包的多个版本，分享这个目录意味着接受同一套包。

启动时已有 uv，或通过 `EXTRA_TOOLS` 安装 uv 时，容器命令入口为无显式目标的 `uv pip install`、`uninstall`、`list`、`freeze`、`show` 使用同一个包目录。指定 `--target`、`--prefix`、`--python`、`--system`，或已激活虚拟环境时，保留 uv 自己的环境选择。未安装 uv 时不会创建 uv 命令入口，也不影响 pip 安装包的使用。启动后手动安装的 uv 需要重启容器以生成入口；直接调用安装目录中的原始可执行文件会绕过这些容器默认规则。

`uv run`、`uv sync`、`uv add`、`uv remove` 使用 `$UV_ENVIRONMENTS_ROOT/projects/<配置标识>`，标识包含工作区路径、Python 选择、`pyproject.toml`、已有的 `uv.lock` 和 `.python-version`。不同项目或依赖配置分开存储；尚无 lockfile 的项目首次生成锁文件后，下次会选择新的配置目录。uv 自己负责解析 workspace 根目录；不支持 `uv workspace dir` 的旧版本保留原生 `.venv` 行为。显式 `UV_PROJECT_ENVIRONMENT`、`--active`、`--script`、`--no-project` 保留原生行为。项目命令会移除容器默认的共享包搜索路径和安装目标，避免共享包覆盖项目依赖，也不会修改用户的 uv 配置文件。

uv 工具环境默认位于 `$UV_ENVIRONMENTS_ROOT/tools`（可用原生 `UV_TOOL_DIR` 覆盖），Python 解释器默认位于 `$EXTRA_TOOLS_ROOT/python-interpreters`（可用原生 `UV_PYTHON_INSTALL_DIR` 覆盖）。uv/uvx 程序本身仍由 `EXTRA_TOOLS_ROOT` 管理。`PYTHON_PACKAGES` 保留原有的配置隔离和失败恢复，环境移至 `$UV_ENVIRONMENTS_ROOT/packages/`，不会把不同容器声明的包配置合并进 `pythonlib`。

手动激活普通 venv 后直接运行 pip 时，继承的 `PIP_TARGET` 仍然有效。需要项目隔离时取消这些默认值，例如 `env -u PIP_TARGET -u PYTHONPATH .venv/bin/python -m pip install requests`。项目安装器可以绕过默认目录；使用 pip 的 `--user`、`--prefix` 等与 `PIP_TARGET` 冲突的选项时，也需要先取消 `PIP_TARGET`。

跨容器共享虚拟环境仍要求相同的容器内路径和兼容的解释器、架构、系统库，通常还要挂载对应的解释器目录。不要让不同依赖需求同时修改同一项目环境；`uv add/remove/sync` 会修改选中的环境。普通 pip 共享目录的并发手动安装也需要调用方协调。

镜像环境提供默认路径，Bash 登录 shell 会按实际 home 和 `*_ROOT` 重新计算；`dev-go`、`dev-ssh` 的 SSH 配置也传递这些变量。`paseo`、`t3code`、`orca` 的静态 PATH 使用 `/tmp/agent-cli/bin`，启动时由 common 原子链接到当前 `AGENT_CLI_ROOT/bin`，因此本地和共享模式都可直接执行 `docker exec -it paseo codex login`。入口保存在本容器私有的 `/tmp/agent-cli`，不写入共享卷，也不退回 home 中残留的 CLI；不要把该内部入口目录用作安装根目录。本地模式仍会识别通过该入口运行的脚本型 CLI，运行期间推迟更新和清理。只有静态 PATH 已接入此入口的镜像才创建它，其他 common 消费者保持原行为。

直接执行命令不会继承入口进程后来导出的环境变量。其他镜像，或通过单次 `docker exec -e AGENT_CLI_ROOT=...` 更换根目录时，仍使用 `bash -lc '你的命令'`。

## 六、共享工具目录（tool-manager）

一台主机运行多个开发容器时，由 `tool-manager` 集中安装一份 Agent CLI 和开发工具，其他容器只读使用，节省磁盘并统一版本。单容器部署不受影响。

### 工具角色

`TOOLS_ROLE` 决定容器如何使用 `AGENT_CLI_ROOT` 和 `EXTRA_TOOLS_ROOT`，同时作用于 Agent CLI 和开发工具。未设置时为 `local`，行为与之前完全一致。

| 角色 | 行为 |
| --- | --- |
| `local`（默认） | 容器自行安装、更新和管理，即前几节描述的行为 |
| `manage` | 集中维护共享目录：不采纳镜像自带的 Go、Python 等工具，只使用和发布真实路径位于共享目录内的版本；CLI 更新不扫描进程，旧版本由 `daemon` 每轮更新后或 `prune` 按保留数量清理；忽略 `PYTHON_PACKAGES` |
| `readonly` | 只读使用共享目录：不安装、不下载、不更新、不清理、不加锁，不写入共享目录；启动时从共享目录选择版本，在本容器 `/tmp/extra-tools` 生成命令入口，此后跟随管理端的更新自动切换（见[版本自动切换](#版本自动切换)）；所需工具尚未安装时日志给出 `WARNING` 并继续启动，管理端装好后命令即可使用 |

`readonly` 角色下：

- `EXTRA_TOOLS` 只用于选择版本：留空或 `none` 使用共享目录中的全部工具，每个工具取最高版本；列出时只使用所列工具，如 `go@1.26,python@3.13`。`lts` 等频道名取最高的已装版本。
- CLI 入口在共享目录的 `bin/` 中，所有已装 CLI 都在 `PATH` 上；`AGENT_CLIS` 只用于启动检查，`none` 不检查，指定的版本与共享版本不一致时只提示。
- 忽略 `PYTHON_PACKAGES`、`CLI_INSTALL_MODE`、`TOOLS_INSTALL_MODE` 和更新间隔。项目依赖使用 uv 项目或 `uv pip install`，写入本容器 home。
- uv 不自动下载缺失的 Python（默认 `UV_PYTHON_DOWNLOADS=manual`），缺失版本由 `tool-manager` 安装；自定义 `UV_PYTHON_INSTALL_DIR` 时不受此限制。
- 管理端更新后，新执行的命令直接使用新版本，不需要重启消费容器；跨主版本（Python 为跨次版本）的升级等容器重启再切换。CLI 入口共享，新会话立即使用新版本。

### 路径约定

管理端和消费端使用相同的容器内路径。agy 入口、uv 解释器链接等使用绝对路径，路径不同就无法解析。

| 内容 | 容器内路径 | 管理端 | 消费端 |
| --- | --- | --- | --- |
| Agent CLI（`AGENT_CLI_ROOT`） | `/opt/shared/agent-cli` | 读写 | `:ro` |
| 开发工具（`EXTRA_TOOLS_ROOT`） | `/opt/shared/extra-tools` | 读写 | `:ro` |
| CLI 命令入口 | `$AGENT_CLI_ROOT/bin`，各容器共用 | | |
| 工具命令入口 | `/tmp/extra-tools/bin`，各容器本地，启动时重建 | | |

`tool-manager` 和 `dev-ssh` 镜像已设置这两个 `*_ROOT`；其他镜像接入时在 Compose 中显式设置，不依赖 `$HOME` 推导。`dev-ssh` 的 sshd `SetEnv` 传递 `PATH`、`TOOLS_ROLE`、两个 `*_ROOT` 和代理变量，SSH 登录后即可使用共享工具。`paseo`、`t3code`、`orca` 支持直接 `docker exec` 调用所选根目录中的 CLI；其他镜像使用自定义根目录时可执行 `bash -lc '命令'`。

### tool-manager 子命令

`docker compose up -d` 以默认的 `daemon` 常驻：启动时更新一轮，之后每隔 `UPDATE_INTERVAL` 秒（默认 `86400`，必须为正整数）再更新一轮；某一轮失败只记录日志，下一轮照常进行。其他子命令通过 `docker compose run --rm tool-manager [子命令]` 执行，完成即退出，可以与常驻实例同时运行（安装和更新有共享锁）：

| 子命令 | 作用 |
| --- | --- |
| `daemon`（默认） | 常驻，立即执行一轮 `update`，之后按 `UPDATE_INTERVAL` 周期执行；每轮成功后自动清理旧版本，见[版本切换与清理](#版本切换与清理) |
| `update` | 按 `AGENT_CLIS`、`EXTRA_TOOLS` 检查一轮并安装新版本；`*_INSTALL_MODE=overwrite` 时重装 |
| `install` | 只安装缺失项，已有合适版本直接复用 |
| `list` | 列出已装版本，`*` 标记 CLI 入口当前指向的版本，`<- tracks:` 标出指向各开发工具版本的轨道 |
| `verify` | 检查 CLI 入口和各工具版本能运行、真实路径在共享目录内、所选项都已安装；有其他用户不可读的文件时给出警告 |
| `prune [--keep N] [--dry-run] [名称...]` | 每个 CLI 或工具保留 N 个版本（默认 2，CLI 总是保留入口指向的版本），同时清理链接到共享目录外的版本和中断的安装残留 |

`install` 和 `update` 结束时执行 `verify`，退出码反映校验结果；`daemon` 每轮同样校验，结果只写入日志。单次执行的 `install`、`update` 不清理旧版本。其他命令原样执行，如 `run --rm tool-manager bash`。

### 版本自动切换

管理端在共享目录中为每个开发工具维护一组“轨道”链接，类似路牌：`go/tracks/1.27` 指向已安装的最高 1.27.x，`go/tracks/1` 指向最高的 1.x，`latest` 指向最高版本。每次安装、更新和清理后，管理端都会重新计算并原子切换这些链接。

消费容器启动时不记具体版本目录，而是把命令入口接到某个轨道上。命令每次执行都会重新沿链接找到实际版本，所以管理端切换轨道后，消费端新执行的命令立即使用新版本；已经在运行的进程不受影响。

| 消费端的 `EXTRA_TOOLS` | 跟随的轨道 | 效果 |
| --- | --- | --- |
| 未指定版本，如 `go`、`node` | 启动时所选版本的主版本，如 `1`、`24` | 补丁和次版本自动升级，主版本升级等重启 |
| 未指定版本的 `python` | 启动时所选版本的次版本，如 `3.15` | 只自动升级补丁版本；`pythonlib`、虚拟环境和扩展模块都按次版本区分 |
| 指定版本，如 `go@1.26`、`python@3.14.2` | 所指定的轨道 | 只在该范围内升级；完整版本在 `overwrite` 重装后同样切换 |
| 尚未安装 | 所请求的轨道，未指定版本时为 `latest` | 先生成命令入口，管理端装好后即可使用；重启后按上面的规则选择轨道 |

共享目录还没有轨道（旧版管理端）时，消费端直接使用所选版本目录，与之前相同，重启才切换。`local` 角色不使用轨道。

### 版本切换与清理

- `daemon` 每轮更新并校验成功后自动清理旧版本，保留数量由 `PRUNE_KEEP` 设置（默认 `2`，`0` 关闭自动清理）；校验失败的轮次不清理，保留全部旧版本以便回退：

  | 内容 | 自动清理的保留范围 |
  | --- | --- |
  | Agent CLI | 每个 CLI 保留 `PRUNE_KEEP` 个，总是包含入口指向的版本 |
  | 开发工具 | 每个次版本（如 Go 1.26.x、1.27.x）各保留 `PRUNE_KEEP` 个，总是包含管理端当前选择的版本；固定 `go@1.26` 的消费容器不受影响，固定完整版本（如 `go@1.26.1`）的可能失效，应增大 `PRUNE_KEEP` 或改为固定次版本 |
  | Python | 不自动清理，只能执行 `prune python` |

- CLI 更新时原子切换 `bin/` 入口，正在运行的会话继续使用原来的版本。清理看不到其他容器的进程：默认保留 2 个版本时，会话所用的版本要到再出两个新版本后才会删除；会话需要长期不重启时增大 `PRUNE_KEEP`。
- 手动 `prune` 不区分次版本，每个工具总共只保留 N 个，适合清掉不再使用的次版本，应在空闲时执行。清理后重新计算轨道：指向已删除版本的轨道随之移除，固定使用这些版本的消费容器会失效。未指定名称时 `prune` 跳过 python：各容器 home 中的虚拟环境引用共享解释器，管理端看不到这些引用。确认后执行 `prune python`，同时删除不再被引用的 uv 解释器。
- 管理端以 `umask 022` 写入，目录对其他用户可读，消费端可以使用不同的 UID。
- 同一共享目录不要再以 `local` 角色写入：`local` 可能采纳镜像内工具，留下指向共享目录外的链接（`verify` 报告，`prune` 清理），还会按进程扫描清理 CLI 旧版本。
- agy 由官方安装器安装并自带更新命令；只读挂载下它的自更新会失败，统一由管理端定时更新。

### 多容器示例

一台主机（如 mini-dell，UID/GID `1000:1000`）上的目录布局：

```text
containers/
├── shared/
│   ├── agent-cli/     # tool-manager 读写，其他容器只读
│   ├── extra-tools/
│   └── codebase/      # 源码，各开发容器读写
├── tool-manager/compose.yml
├── dev-ssh/compose.yml
└── t3code/compose.yml …
```

先创建共享目录并设置属主：

```bash
mkdir -p shared/agent-cli shared/extra-tools shared/codebase
sudo chown 1000:1000 shared/agent-cli shared/extra-tools shared/codebase
```

管理项目 `tool-manager/compose.yml`，常驻并每天更新：

```yaml
services:
  tool-manager:
    image: ghcr.io/nov12/tool-manager:latest
    restart: unless-stopped
    user: "1000:1000"
    environment:
      UPDATE_INTERVAL: 86400
      AGENT_CLIS: pi,agy
      EXTRA_TOOLS: uv,go,python
    volumes:
      - ../shared/agent-cli:/opt/shared/agent-cli
      - ../shared/extra-tools:/opt/shared/extra-tools
```

```bash
docker compose -f tool-manager/compose.yml up -d                        # 常驻，立即更新并按周期更新
docker compose -f tool-manager/compose.yml logs -f tool-manager         # 查看每轮更新结果
docker compose -f tool-manager/compose.yml run --rm tool-manager list   # 单次命令，执行完即退出
```

只读消费项目，以 `dev-ssh/compose.yml` 为例：

```yaml
services:
  dev-ssh:
    image: ghcr.io/nov12/dev-ssh:latest
    restart: unless-stopped
    user: "1000:1000"
    ports:
      - "2222:22"
    environment:
      PUBLIC_KEY: "ssh-ed25519 AAAA... user@laptop"
      TOOLS_ROLE: readonly
      AGENT_CLI_ROOT: /opt/shared/agent-cli
      EXTRA_TOOLS_ROOT: /opt/shared/extra-tools
      AGENT_CLIS: none
      EXTRA_TOOLS: none
    volumes:
      - ./home:/home/apple
      - ./config:/config
      - ./go-data:/go
      - ../shared/codebase:/workspace
      - ../shared/agent-cli:/opt/shared/agent-cli:ro
      - ../shared/extra-tools:/opt/shared/extra-tools:ro
```

`./home`、`./config`、`./go-data` 需归 `1000:1000` 所有；sshd 要求 home 不能对组或其他用户可写。其他镜像同样包含这些角色，接入方式相同：设置 `TOOLS_ROLE: readonly`、两个 `*_ROOT` 和只读挂载，`AGENT_CLIS`、`EXTRA_TOOLS` 设为 `none`。这些镜像尚未逐一验证共享模式。

## 七、出站代理

宿主机能直连 npm、GitHub、PyPI 和模型 API 时不需要配置代理。需要时在 Compose 中取消注释 `HTTP_PROXY` / `HTTPS_PROXY`，作用范围包括启动安装、Agent CLI 和主服务自身的出站请求。

| 行为 | 说明 |
| --- | --- |
| 大小写补齐 | 只设置大写或小写一种时，入口补齐另一种（curl 只读小写 `http_proxy`，部分工具只读大写），已有值不覆盖 |
| 回环直连 | 设置任一代理后，`NO_PROXY` 自动追加 `localhost,127.0.0.1,::1`，健康检查、本机配对和插件回环不经过代理 |
| Node 服务 | 同时导出 `NODE_USE_ENV_PROXY=1`，让 Node 内置 `fetch` / `http` 使用代理；显式设置该变量时保留原值 |
| SSH 会话 | `dev-go`、`dev-ssh` 把代理变量写入 sshd `SetEnv`，登录后的 shell 同样生效 |

注意事项：

- 代理地址必须是容器内可达的地址。`127.0.0.1` 指容器自身；使用宿主机代理时填局域网 IP，或在 Compose 中加 `extra_hosts: ["host.docker.internal:host-gateway"]` 后使用 `http://host.docker.internal:端口`。
- 优先使用 HTTP(S) 代理。npm 和 Node 不支持 `ALL_PROXY` / SOCKS，`ALL_PROXY` 只对 curl 等部分工具生效。
- 访问同一 Compose 中的其他服务、内网 Git 或私有镜像源时，把对应主机名或服务名加入 `NO_PROXY`。
- 也可以在宿主机 `~/.docker/config.json` 的 `proxies` 中统一配置，Docker 会为新容器注入同样的变量，入口按上表处理。

## 八、镜像要求

- Linux/glibc（x86_64、arm64），Bash 4.3+，coreutils、findutils、awk、util-linux（flock）、libnss-wrapper、curl、CA 证书、tar、gzip、unzip、jq。CLI 另需 Node/npm；开发工具安装不依赖 Node。
- 必备工具、动态库、编译链接器放 Dockerfile；common 不运行系统包管理器。CLI 更新固定使用镜像自带的 Node/npm，主服务也固定使用镜像自带的运行时，不随可选 Node/Bun 切换。
