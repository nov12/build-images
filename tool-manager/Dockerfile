# syntax=docker/dockerfile:1

ARG NODE_VERSION=lts

# 管理端只包含安装器及其运行依赖：Node/npm 安装 Agent CLI，不内置任何语言 SDK
FROM node:${NODE_VERSION}-trixie-slim AS runtime-system

ARG USER_UID=666
ARG USER_GID=666

# 管理端与消费端使用同一组容器内路径，入口中的绝对路径才能在各容器解析；
# 命名卷首次挂载时沿用这两个目录的属主
RUN set -eux; \
    apt-get update; \
    DEBIAN_FRONTEND=noninteractive apt-get upgrade -y --no-install-recommends; \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        ca-certificates \
        curl \
        git \
        jq \
        libnss-wrapper \
        tini \
        tzdata \
        unzip \
        util-linux \
        xz-utils \
    ; \
    rm -rf /var/lib/apt/lists/*; \
    \
    userdel node; \
    if getent group node >/dev/null; then \
        groupdel node; \
    fi; \
    rm -rf /home/node; \
    install -d -m 0755 -o "$USER_UID" -g "$USER_GID" /opt/shared/agent-cli /opt/shared/extra-tools; \
    \
    node --version; \
    npm --version; \
    jq --version; \
    flock --version; \
    git --version

ENV LANG=C.UTF-8 \
    TOOLS_ROLE=manage \
    AGENT_CLI_ROOT=/opt/shared/agent-cli \
    EXTRA_TOOLS_ROOT=/opt/shared/extra-tools \
    PATH="/opt/shared/agent-cli/bin:/tmp/extra-tools/bin:${PATH}"

# 使用仓库根目录作为构建上下文，复用公共安装器
COPY --chmod=755 common/ /usr/local/lib/container-common/
COPY --chmod=755 tool-manager/entrypoint.sh /usr/local/bin/tool-manager

ENV LD_PRELOAD=libnss_wrapper.so \
    NSS_WRAPPER_PASSWD=/tmp/container-user/passwd \
    NSS_WRAPPER_GROUP=/tmp/container-user/group

USER ${USER_UID}:${USER_GID}

WORKDIR /opt/shared

# 默认常驻并按 UPDATE_INTERVAL 周期更新；-g 把停止信号转发给整个进程组，进行中的下载也能及时退出
ENTRYPOINT ["/usr/bin/tini", "-g", "--", "/usr/bin/env", "-u", "LD_PRELOAD", "/usr/local/bin/tool-manager"]

CMD ["daemon"]
