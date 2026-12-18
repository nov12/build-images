# syntax=docker/dockerfile:1

ARG NODE_VERSION=lts

# 通用 SSH 开发机：只带基础开发工具和 Node/npm（Agent CLI 与公共脚本的运行依赖）；
# Go、Python、uv 等工具链由 tool-manager 维护的共享卷提供，Task 不在共享工具中，仍然内置
FROM node:${NODE_VERSION}-trixie-slim AS runtime-system

ARG TARGETARCH
ARG TASK_VERSION
ARG USER_NAME=apple
ARG USER_UID=666
ARG USER_GID=666

RUN set -eux; \
    apt-get update; \
    DEBIAN_FRONTEND=noninteractive apt-get upgrade -y --no-install-recommends; \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        build-essential \
        ca-certificates \
        curl \
        fd-find \
        gh \
        git \
        git-lfs \
        jq \
        less \
        libnss-wrapper \
        make \
        netbase \
        openssh-client \
        openssh-server \
        pkg-config \
        procps \
        ripgrep \
        rsync \
        tar \
        tini \
        tzdata \
        unzip \
        util-linux \
        wget \
        xz-utils \
    ; \
    rm -rf /var/lib/apt/lists/*; \
    ln -s /usr/bin/fdfind /usr/local/bin/fd; \
    \
    userdel node; \
    if getent group node >/dev/null; then \
        groupdel node; \
    fi; \
    rm -rf /home/node; \
    \
    if [ -z "$TASK_VERSION" ]; then \
        TASK_VERSION="$(curl -fsSL --retry 3 https://api.github.com/repos/go-task/task/releases/latest | jq -er 'select(.draft == false and .prerelease == false) | .tag_name')"; \
    fi; \
    printf '%s\n' "$TASK_VERSION" | grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+$'; \
    TASK_ARCHIVE="task_linux_${TARGETARCH}.tar.gz"; \
    curl -fsSL --retry 3 \
        "https://github.com/go-task/task/releases/download/${TASK_VERSION}/${TASK_ARCHIVE}" \
        -o "/tmp/${TASK_ARCHIVE}"; \
    curl -fsSL --retry 3 \
        "https://github.com/go-task/task/releases/download/${TASK_VERSION}/task_checksums.txt" \
        -o /tmp/task_checksums.txt; \
    cd /tmp; \
    TASK_SHA256="$(awk -v file="$TASK_ARCHIVE" '$2 == file {print $1}' task_checksums.txt)"; \
    test "$(printf '%s\n' "$TASK_SHA256" | wc -l)" -eq 1; \
    test "${#TASK_SHA256}" -eq 64; \
    echo "${TASK_SHA256}  ${TASK_ARCHIVE}" | sha256sum -c -; \
    mkdir -p /usr/local/share/build-images; \
    printf '%s  %s\n' "$TASK_SHA256" "$TASK_ARCHIVE" > /usr/local/share/build-images/task-SHA256SUMS; \
    tar -xzf "$TASK_ARCHIVE" task; \
    install -m 755 task /usr/local/bin/task; \
    rm -rf /tmp/task /tmp/task_checksums.txt "/tmp/${TASK_ARCHIVE}"; \
    \
    install -d -m 0755 -o "$USER_UID" -g "$USER_GID" "/home/$USER_NAME" /workspace; \
    install -d -m 1777 /config /go; \
    install -d -m 0755 /run/sshd; \
    install -d -m 0755 /opt/shared/agent-cli /opt/shared/extra-tools; \
    \
    node --version; \
    npm --version; \
    task --version; \
    git --version; \
    git lfs version; \
    gh --version | head -n 1; \
    rg --version | head -n 1; \
    fd --version; \
    make --version | head -n 1; \
    gcc --version | head -n 1; \
    ssh -V; \
    rsync --version | head -n 1; \
    rm -f /etc/ssh/ssh_host_*

# 默认只读使用共享卷；挂载路径与 tool-manager 一致，入口中的绝对路径才能解析。
# Go 模块和构建缓存放在 /go，与共享卷中的 SDK 分开；GOTOOLCHAIN=local 不自动下载其他 Go 版本。
ENV LANG=C.UTF-8 \
    TOOLS_ROLE=readonly \
    AGENT_CLI_ROOT=/opt/shared/agent-cli \
    EXTRA_TOOLS_ROOT=/opt/shared/extra-tools \
    AGENT_CLIS=none \
    GOPATH=/go \
    GOCACHE=/go/cache \
    GOTOOLCHAIN=local \
    PATH="/opt/shared/agent-cli/bin:/tmp/extra-tools/bin:/go/bin:${PATH}"

# 使用仓库根目录作为构建上下文，复用公共初始化脚本
COPY --chmod=755 common/ /usr/local/lib/container-common/
COPY common/profile.sh /etc/profile.d/container-common.sh
COPY --chmod=755 dev-ssh/entrypoint.sh /usr/local/bin/entrypoint

ENV LD_PRELOAD=libnss_wrapper.so \
    NSS_WRAPPER_PASSWD=/tmp/container-user/passwd \
    NSS_WRAPPER_GROUP=/tmp/container-user/group

USER ${USER_UID}:${USER_GID}

WORKDIR /workspace

EXPOSE 22

ENTRYPOINT ["/usr/bin/tini", "-g", "--", "/usr/bin/env", "-u", "LD_PRELOAD", "/usr/local/bin/entrypoint"]

CMD ["/usr/sbin/sshd", "-D", "-e"]
