# syntax=docker/dockerfile:1

ARG NODE_VERSION=lts

# 从校验过的同版本官方发布包提取无头服务端。
FROM --platform=$BUILDPLATFORM alpine:3 AS orca-assets

RUN apk add --no-cache \
    ca-certificates \
    curl \
    tar

ARG ORCA_VERSION
ARG TARGETARCH

RUN set -eux; \
    test -n "$ORCA_VERSION"; \
    case "$TARGETARCH" in \
        amd64) ARCH=x64 ;; \
        arm64) ARCH=arm64 ;; \
        *) echo "Unsupported architecture: $TARGETARCH"; exit 1 ;; \
    esac; \
    \
    ASSET="orca-server-linux-${ARCH}.tar.gz"; \
    URL="https://github.com/stablyai/orca/releases/download/v${ORCA_VERSION}"; \
    \
    mkdir -p /opt/orca /tmp/download; \
    cd /tmp/download; \
    \
    curl -fL --retry 3 -o "$ASSET" "$URL/$ASSET"; \
    curl -fL --retry 3 -o orca-server-sha256sums.txt "$URL/orca-server-sha256sums.txt"; \
    \
    EXPECTED="$(awk -v f="$ASSET" '$2 == f {print $1}' orca-server-sha256sums.txt)"; \
    test "$(printf '%s\n' "$EXPECTED" | wc -l)" -eq 1; \
    test -n "$EXPECTED"; \
    printf '%s  %s\n' "$EXPECTED" "$ASSET" | sha256sum -c -; \
    \
    tar -xzf "$ASSET" -C /opt/orca --strip-components=1; \
    test -s /opt/orca/bin/orca-ide; \
    test -s /opt/orca/orcad/out/cli/index.js; \
    test -s /opt/orca/orcad/orcad-server.js

# 运行环境
FROM node:${NODE_VERSION}-trixie-slim AS runtime-system

ARG ORCA_VERSION
ARG USER_UID=666
ARG USER_GID=666

# 只安装运行和 Agent 远程/协作核心工具
RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get upgrade -y --no-install-recommends \
    && apt-get install -y --no-install-recommends \
        bash \
        ca-certificates \
        coreutils \
        curl \
        findutils \
        gh \
        git \
        gzip \
        jq \
        libatomic1 \
        libicu76 \
        libnss-wrapper \
        libsqlite3-0 \
        libssl3t64 \
        openssh-client \
        procps \
        ripgrep \
        rsync \
        sshpass \
        tar \
        tini \
        unzip \
        util-linux \
    && rm -rf /var/lib/apt/lists/*

# 复用基础镜像的非 root 用户，默认 UID/GID 为 666:666
RUN set -eux; \
    if ! getent group "$USER_GID" >/dev/null; then \
        groupadd -g "$USER_GID" agent; \
    fi; \
    if [ "$(id -u node)" != "$USER_UID" ]; then \
        usermod -u "$USER_UID" node; \
    fi; \
    usermod -g "$USER_GID" node; \
    \
    install -d -m 0755 \
        -o "$USER_UID" -g "$USER_GID" \
        /home/node /home/node/agent-cli /home/node/extra-tools /home/node/pythonlib /home/node/uvenvs /workspace

COPY --from=orca-assets /opt/orca/ /opt/orca/
COPY --from=orca-assets /tmp/download/orca-server-sha256sums.txt /usr/local/share/build-images/orca-server-sha256sums.txt

RUN /opt/orca/bin/orca-ide --help >/dev/null \
    && test "$(/opt/orca/bin/orca-ide --version)" = "${ORCA_VERSION}" \
    && gh --version >/dev/null \
    && ssh -V >/dev/null 2>&1 \
    && sshpass -V >/dev/null \
    && rsync --version >/dev/null

ENV LANG=C.UTF-8 \
    HOME=/home/node \
    PATH="/opt/orca/bin:/home/node/agent-cli/bin:/tmp/extra-tools/bin:/home/node/pythonlib/bin:/home/node/.local/bin:${PATH}" \
    ORCA_TELEMETRY_DISABLED=1 \
    CLI_UPDATE_INTERVAL=86400

COPY --chmod=755 common/ /usr/local/lib/container-common/
COPY common/profile.sh /etc/profile.d/container-common.sh
COPY --chmod=755 orca/entrypoint.sh /usr/local/lib/orca/entrypoint.sh

ENV PIP_TARGET=/home/node/pythonlib \
    PYTHONPATH=/home/node/pythonlib

ENV LD_PRELOAD=libnss_wrapper.so \
    NSS_WRAPPER_PASSWD=/tmp/container-user/passwd \
    NSS_WRAPPER_GROUP=/tmp/container-user/group

USER node

WORKDIR /workspace

EXPOSE 6768

ENTRYPOINT ["/usr/bin/tini", "--", "/usr/bin/env", "-u", "LD_PRELOAD", "/usr/local/lib/orca/entrypoint.sh"]

CMD ["orca-ide", "serve", "--bind", "0.0.0.0", "--port", "6768"]
