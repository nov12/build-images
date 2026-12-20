# syntax=docker/dockerfile:1

# 所有最终镜像使用同一 Python 版本和 Debian 发行版
# CuPy 暂无 Python 3.15 预编译包，GPU 镜像需要保持在 3.14
ARG PYTHON_VERSION=3.14.11

# 构建和运行时均可指定时区
ARG TZ=Asia/Shanghai

# 依赖构建环境
FROM python:${PYTHON_VERSION}-slim-trixie AS deps-base

# 仅安装依赖组，无需复制平台源码或版本文件
COPY pyproject.toml /tmp/pyproject.toml

# 创建虚拟环境，使用支持依赖组的 pip
RUN python -m venv /opt/venv \
    && /opt/venv/bin/python -m pip install --no-cache-dir --upgrade 'pip>=25.1,<27'

# 实盘依赖，包括基础引擎、Redis、PostgreSQL 和 TqSdk
FROM deps-base AS live-deps

# 仅使用预编译包，检查依赖并记录版本，最后移除 pip
RUN /opt/venv/bin/python -m pip install --no-cache-dir --no-compile --only-binary=:all: \
        --group /tmp/pyproject.toml:live-image \
    && /opt/venv/bin/python -m pip check \
    && /opt/venv/bin/python -m pip freeze > /opt/venv/requirements.freeze.txt \
    && /opt/venv/bin/python -m pip uninstall -y pip

# 研究依赖，包括数据分析、参数优化和 Web 服务依赖
FROM deps-base AS research-deps

RUN /opt/venv/bin/python -m pip install --no-cache-dir --no-compile --only-binary=:all: \
        --group /tmp/pyproject.toml:research-image \
    && /opt/venv/bin/python -m pip check \
    && /opt/venv/bin/python -m pip freeze > /opt/venv/requirements.freeze.txt \
    && /opt/venv/bin/python -m pip uninstall -y pip

# 预装与 DuckDB 版本匹配的 httpfs 扩展，关闭自动安装后加载以校验，-B 避免向虚拟环境写入字节码
RUN mkdir -p /opt/duckdb-extensions \
    && /opt/venv/bin/python -B -c "import duckdb; c=duckdb.connect(':memory:'); c.execute(\"SET extension_directory='/opt/duckdb-extensions'\"); c.execute('INSTALL httpfs'); c.execute('SET autoinstall_known_extensions=false'); c.execute('LOAD httpfs'); c.close()" \
    && chmod -R a+rX /opt/duckdb-extensions

# GPU 研究依赖，在研究依赖基础上增加 CuPy 及 CUDA 用户态运行库，宿主机驱动由容器运行时挂载
FROM deps-base AS research-cuda-deps

RUN /opt/venv/bin/python -m pip install --no-cache-dir --no-compile --only-binary=:all: \
        --group /tmp/pyproject.toml:research-cuda-image \
    && /opt/venv/bin/python -m pip check \
    && /opt/venv/bin/python -m pip freeze > /opt/venv/requirements.freeze.txt \
    && /opt/venv/bin/python -m pip uninstall -y pip

# 预装与 DuckDB 版本匹配的 httpfs 扩展，关闭自动安装后加载以校验，-B 避免向虚拟环境写入字节码
RUN mkdir -p /opt/duckdb-extensions \
    && /opt/venv/bin/python -B -c "import duckdb; c=duckdb.connect(':memory:'); c.execute(\"SET extension_directory='/opt/duckdb-extensions'\"); c.execute('INSTALL httpfs'); c.execute('SET autoinstall_known_extensions=false'); c.execute('LOAD httpfs'); c.close()" \
    && chmod -R a+rX /opt/duckdb-extensions

# 公共运行环境，仅包含 Python 和系统运行库
FROM python:${PYTHON_VERSION}-slim-trixie AS runtime

ARG TZ

# 非 root 用户默认 UID/GID 为 666:666
ARG APP_UID=666
ARG APP_GID=666

# 基础镜像已包含 CA 证书和时区数据，仅创建用户及挂载目录
RUN set -eux; \
    python -m pip uninstall -y pip; \
    rm -rf /root/.cache; \
    groupadd --gid "${APP_GID}" app; \
    useradd --uid "${APP_UID}" --gid "${APP_GID}" --create-home \
        --shell /usr/sbin/nologin app; \
    install -d -o root -g root -m 0755 /pythonlib /pythonlib/strategy_engine; \
    install -d -o "${APP_UID}" -g "${APP_GID}" -m 0755 /workdir /research

# 使用虚拟环境和外部挂载源码，关闭字节码写入与标准输出缓冲
ENV PATH="/opt/venv/bin:${PATH}" \
    PYTHONPATH="/pythonlib" \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    HOME="/home/app" \
    TZ="${TZ}"

USER app:app

# 实盘运行镜像
FROM runtime AS live

# 仅复制实盘依赖
COPY --from=live-deps /opt/venv /opt/venv

WORKDIR /workdir

# 源码建议只读挂载，实盘配置和状态目录需允许运行用户写入
VOLUME ["/pythonlib/strategy_engine", "/workdir"]

ENTRYPOINT ["python", "-m", "strategy_engine"]

CMD ["--help"]

# 研究运行环境，CPU 和 GPU 镜像共用
FROM runtime AS research-runtime

# 启动研究 Web 服务时需监听 0.0.0.0 和此端口
ARG RESEARCH_PORT=8765
ENV RESEARCH_PORT="${RESEARCH_PORT}"
EXPOSE ${RESEARCH_PORT}/tcp

# 预装 DuckDB 扩展目录，只读，由研究代码设置为 extension_directory
ENV STRATFORGE_DUCKDB_EXTENSION_DIR="/opt/duckdb-extensions"

WORKDIR /research

# 源码建议只读挂载，研究数据和任务状态目录需允许运行用户写入
VOLUME ["/pythonlib/strategy_engine", "/research"]

ENTRYPOINT ["python", "-m", "strategy_engine.research.cli"]

CMD ["--help"]

# 研究运行镜像
FROM research-runtime AS research

# 仅复制研究依赖及预装 DuckDB 扩展
COPY --from=research-deps /opt/venv /opt/venv
COPY --from=research-deps /opt/duckdb-extensions /opt/duckdb-extensions

# GPU 研究运行镜像，需宿主机安装 NVIDIA 驱动和 Container Toolkit，并以 --gpus 启动
FROM research-runtime AS research-cuda

# 未设置时 Container Toolkit 只挂载 utility，缺少 libcuda 会导致 CuPy 无法使用 GPU
ENV NVIDIA_DRIVER_CAPABILITIES="compute,utility"

# 仅复制 GPU 研究依赖及预装 DuckDB 扩展
COPY --from=research-cuda-deps /opt/venv /opt/venv
COPY --from=research-cuda-deps /opt/duckdb-extensions /opt/duckdb-extensions
