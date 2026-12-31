# syntax=docker/dockerfile:1

ARG NODE_VERSION=lts

# 安装官方 npm 发行包，包含 daemon 和 Web UI
FROM node:${NODE_VERSION}-trixie-slim AS paseo-builder

ARG PASEO_VERSION

# sherpa-onnx 已携带运行库，避免重复下载额外的 ONNX 运行时
ENV ONNXRUNTIME_NODE_INSTALL=skip

# 原生终端模块没有可用预编译包时，允许在构建阶段编译
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates \
        g++ \
        git \
        make \
        python3 \
    && rm -rf /var/lib/apt/lists/*

COPY <<'JSON' /opt/paseo/package.json
{
  "private": true,
  "allowScripts": {
    "esbuild": true,
    "msgpackr-extract": true,
    "node-pty": true
  }
}
JSON

RUN set -eux; \
    test -n "$PASEO_VERSION"; \
    npm install --prefix /opt/paseo \
        --save-exact \
        --omit=dev --include=optional \
        --no-audit --no-fund --no-update-notifier --cache /tmp/build-npm-cache \
        "@getpaseo/cli@$PASEO_VERSION"; \
    test -s /opt/paseo/node_modules/@getpaseo/server/dist/server/web-ui/index.html; \
    test -s /opt/paseo/package-lock.json; \
    rm -rf /opt/paseo/node_modules/node-pty/src \
        /opt/paseo/node_modules/node-pty/third_party \
        /opt/paseo/node_modules/node-pty/build/Release/obj.target; \
    rm -rf /tmp/build-npm-cache

# 临时修复 Codex 未登录仍公布内置模型；升级必须重新审阅，禁止静默跳过补丁。
# 补丁和离线行为检查留在构建阶段，不增加运行时入口或额外文件。
RUN node --input-type=module <<'NODE'
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFileSync, writeFileSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
import { pathToFileURL } from 'node:url';
const root = '/opt/paseo/node_modules/@getpaseo/server';
const version = JSON.parse(readFileSync(`${root}/package.json`, 'utf8')).version;
const filename = `${root}/dist/server/server/agent/providers/codex-app-server-agent.js`;
const source = readFileSync(filename, 'utf8');
function assertCompatible(version, source, expectedHash = 'ebb4ced272e64e285c7761b04252e0a4b37503175d46e92bf28f27416415e03a') {
  assert.equal(version, '0.23.2', 'Review the Codex authentication patch before upgrading @getpaseo/server');
  assert.equal(createHash('sha256').update(source).digest('hex'), expectedHash,
    'Paseo authentication patch source changed; review the provider and snapshot manager');
}
assertCompatible(version, source);
const before = `            if (!client)
                throw new Error("Codex app-server did not start");
            const rawResponse = await readCodexModelPages`;
const after = `            if (!client)
                throw new Error("Codex app-server did not start");
            const authConfigResponse = await runProviderRefreshActivity(context, "config/read.auth", () => client.request("config/read", {}));
            const authConfig = authConfigResponse?.config;
            if (!isRecord(authConfig))
                throw new Error("Unexpected Codex config/read response while checking authentication");
            // Only gate the default login path. Profiles and explicit provider configuration can
            // use env_key, bearer tokens, external commands or headers without a Codex account.
            if ((authConfig.model_provider == null || authConfig.model_provider === "openai") &&
                authConfig.profile == null && authConfig.model_providers?.openai == null) {
                const accountState = await runProviderRefreshActivity(context, "account/read", () => client.request("account/read", { refreshToken: false }));
                if (!isRecord(accountState) || typeof accountState.requiresOpenaiAuth !== "boolean" ||
                    !(accountState.account === null || (isRecord(accountState.account) && typeof accountState.account.type === "string")))
                    throw new Error("Unexpected Codex account/read response while checking authentication");
                if (accountState.requiresOpenaiAuth && accountState.account === null)
                    throw Object.assign(new Error("Authentication required. Use the sign-in command in provider settings, then check again."), { code: "PASEO_CODEX_AUTH_REQUIRED" });
            }
            const rawResponse = await readCodexModelPages`;
assert.equal(source.split(before).length, 2, 'Missing or ambiguous Codex catalog patch location');
const patched = source.replace(before, after);
assert.throws(() => assertCompatible('0.23.3', source), /Review the Codex authentication patch/);
assert.throws(() => assertCompatible(version, `${source}\n`), /source changed/);
assert.throws(() => assertCompatible(version, patched), /source changed/);

// Confirmed sign-out must invalidate cached readiness even during a background refresh.
// Only our typed failure bypasses the upstream protection for transient catalogue errors.
const snapshotFilename = `${root}/dist/server/server/agent/provider-snapshot-manager.js`;
const snapshotSource = readFileSync(snapshotFilename, 'utf8');
const snapshotHash = 'ae85623e6f24e91f41c5d47ecaa9e2149147f54fd4df97dddb97533a53ab99e7';
assertCompatible(version, snapshotSource, snapshotHash);
let patchedSnapshot = snapshotSource;
for (const [before, after] of [
  ['publish: (entry, { incomplete, binaryFingerprint, onPublished }) => {',
   'publish: (entry, { incomplete, binaryFingerprint, onPublished, authenticationRequired }) => {'],
  [`const outcome = decidePublication({
                        background,
                        previous: current.result,`,
   `const outcome = decidePublication({
                        background: background && !authenticationRequired,
                        previous: current.result,`],
  ['const emitted = setEntry({ ...base, status: "error", enabled: true, error: toErrorMessage(error) }, { incomplete: false });',
   'const emitted = setEntry({ ...base, status: "error", enabled: true, error: toErrorMessage(error) }, { incomplete: false, authenticationRequired: error instanceof Error && error.code === "PASEO_CODEX_AUTH_REQUIRED" });'],
]) {
  assert.equal(patchedSnapshot.split(before).length, 2, 'Missing or ambiguous Codex authentication publication patch location');
  patchedSnapshot = patchedSnapshot.replace(before, after);
}
assert.throws(() => assertCompatible(version, `${snapshotSource}\n`, snapshotHash), /source changed/);
assert.throws(() => assertCompatible(version, patchedSnapshot, snapshotHash), /source changed/);
writeFileSync(filename, patched);
writeFileSync(snapshotFilename, patchedSnapshot);
for (const file of [filename, snapshotFilename]) execFileSync(process.execPath, ['--check', file]);

// Exercise the actual patched provider and snapshot manager, without credentials or network calls.
const { CodexAppServerAgentClient } = await import(pathToFileURL(filename));
const { ProviderSnapshotManager } = await import(pathToFileURL(`${root}/dist/server/server/agent/provider-snapshot-manager.js`));
const { codexInstanceHooks } = await import(pathToFileURL(`${root}/dist/server/server/agent/providers/codex/instance-hooks.js`));
const logger = { debug() {}, info() {}, warn() {}, error() {}, trace() {}, child() { return this; } };
const signedOut = { requiresOpenaiAuth: true, account: null };
let config = {}, account = signedOut, rpcError, disposed = 0;
const calls = [];
const client = new CodexAppServerAgentClient(logger);
client.resolveAutoReviewEnabled = async () => false;
client.isAvailable = async () => true;
client.startAppServer = async () => ({
  async request(method, params) {
    calls.push(method);
    if (rpcError?.method === method) throw rpcError.error;
    if (method === 'config/read') return { config };
    if (method === 'account/read') {
      assert.deepEqual(params, { refreshToken: false });
      return account;
    }
    if (method === 'model/list') return { data: Array.from({ length: 12 }, (_, i) => ({ id: `test-${i}` })) };
    if (method === 'getUserSavedConfig') return { config: {} };
    throw new Error(`Unexpected RPC: ${method}`);
  },
  async dispose() { disposed++; },
});
async function probe({ settings = {}, state = signedOut, error, rejects, checksAccount = true } = {}) {
  config = settings;
  account = state;
  rpcError = error;
  calls.length = 0;
  const previousDisposals = disposed;
  if (rejects) await assert.rejects(client.fetchCatalog({ scope: 'global' }), rejects);
  else assert.equal((await client.fetchCatalog({ scope: 'global' })).models.length, 12);
  assert.equal(disposed, previousDisposals + 1, 'Probe must dispose the app-server on every outcome');
  assert.equal(calls.includes('account/read'), checksAccount);
  if (rejects) assert.equal(calls.includes('model/list'), false, 'Failed authentication must not advertise models');
}
await probe({ rejects: error => /Authentication required/.test(error.message) && error.code === 'PASEO_CODEX_AUTH_REQUIRED' });
await probe({ state: { requiresOpenaiAuth: true, account: { type: 'apiKey' } } });
await probe({ state: { requiresOpenaiAuth: true, account: { type: 'chatgpt' } } });
await probe({ state: { requiresOpenaiAuth: false, account: null } });
for (const settings of [
  { model_provider: 'paseo:codex', model_providers: { 'paseo:codex': { env_key: 'OPENAI_API_KEY', requires_openai_auth: false, base_url: 'https://gateway.invalid/v1' } } },
  { model_provider: 'custom', model_providers: { custom: { requires_openai_auth: false } } },
  { model_provider: 'custom', model_providers: { custom: { env_key: 'OPENAI_API_KEY', requires_openai_auth: true } } },
  { model_provider: 'custom', model_providers: { custom: { experimental_bearer_token: 'test', requires_openai_auth: true } } },
  { model_provider: 'openai', model_providers: { openai: { env_key: 'OPENAI_API_KEY' } } },
  { profile: 'work', profiles: { work: { model_provider: 'custom' } } },
]) await probe({ settings, checksAccount: false });
await probe({ state: {}, rejects: /Unexpected Codex account\/read/ });
await probe({ settings: null, rejects: /Unexpected Codex config\/read/, checksAccount: false });
const transportError = new Error('account transport failure');
await probe({ error: { method: 'account/read', error: transportError }, rejects: error => error === transportError });
const originalStart = client.startAppServer;
const controller = new AbortController();
const accountRequested = Promise.withResolvers();
const canceled = new Error('authentication probe canceled');
const beforeAbortDisposals = disposed;
client.startAppServer = async () => ({
  async request(method) {
    if (method === 'config/read') return { config: {} };
    assert.equal(method, 'account/read');
    accountRequested.resolve();
    return new Promise((_resolve, reject) => controller.signal.addEventListener('abort', () => reject(controller.signal.reason), { once: true }));
  },
  async dispose() { disposed++; },
});
const canceledProbe = client.fetchCatalog({ scope: 'global' }, {
  signal: controller.signal, runActivity: (_name, run) => run(),
});
await accountRequested.promise;
controller.abort(canceled);
await assert.rejects(canceledProbe, error => error === canceled);
assert.equal(disposed, beforeAbortDisposals + 1, 'Cancellation must dispose the app-server exactly once');
client.startAppServer = originalStart;

// A failed catalog must keep its settings entry and CLI-login command, then recover after login.
const manager = new ProviderSnapshotManager({
  logger,
  extraClients: { codex: client },
  builtinInstanceHooks: { codex: codexInstanceHooks },
  instanceStorage: {
    directoryPath: id => `/tmp/paseo-auth-test/${id}`,
    forInstance: () => ({
      isRetired: () => false, track: work => work,
      readSecrets: async () => ({}), secretStatus: async () => ({}),
    }),
  },
});
try {
  config = {}; account = signedOut; rpcError = undefined;
  let [entry] = await manager.listProviders({ wait: true, providers: ['codex'] });
  assert.equal(entry.provider, 'codex');
  assert.equal(entry.status, 'error');
  assert.equal(entry.enabled, true);
  assert.match(entry.error, /Authentication required/);
  assert.match(entry.signInCommand, /codex.*login/);
  assert.equal(entry.models?.length ?? 0, 0);
  account = { requiresOpenaiAuth: true, account: { type: 'apiKey' } };
  await manager.refreshSettingsSnapshot({ providers: ['codex'] });
  [entry] = await manager.listProviders({ wait: true, providers: ['codex'] });
  assert.equal(entry.status, 'ready');
  assert.equal(entry.models.length, 12);
  assert.match(entry.signInCommand, /codex.*login/);
  // Uncertain background failures keep the last ready catalogue, including plain auth-like text.
  for (const error of [transportError, new Error('Authentication required')]) {
    rpcError = { method: 'account/read', error };
    await manager.refreshAllTargets(['codex'], 'background');
    [entry] = await manager.listProviders({ wait: true, providers: ['codex'] });
    assert.equal(entry.status, 'ready');
    assert.equal(entry.models.length, 12);
  }
  rpcError = undefined;
  account = signedOut;
  for (let attempt = 0; attempt < 2; attempt++) {
    await manager.refreshAllTargets(['codex'], 'background');
    [entry] = await manager.listProviders({ wait: true, providers: ['codex'] });
    assert.equal(entry.status, 'error');
    assert.equal(entry.enabled, true);
    assert.match(entry.error, /Authentication required/);
    assert.match(entry.signInCommand, /codex.*login/);
    assert.equal(entry.models?.length ?? 0, 0);
  }
  account = { requiresOpenaiAuth: true, account: { type: 'apiKey' } };
  await manager.refreshAllTargets(['codex'], 'background');
  [entry] = await manager.listProviders({ wait: true, providers: ['codex'] });
  assert.equal(entry.status, 'ready');
  assert.equal(entry.models.length, 12);
} finally {
  await manager.shutdown();
}
console.log('Codex authentication patch: compatibility, cleanup, sign-in command and recovery checks passed');
NODE

# 运行环境
FROM node:${NODE_VERSION}-trixie-slim AS runtime-system

ARG USER_UID=666
ARG USER_GID=666

# 仅保留 Paseo、终端和共用 Agent CLI 管理脚本所需组件
RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get upgrade -y --no-install-recommends \
    && apt-get install -y --no-install-recommends \
        bash \
        ca-certificates \
        coreutils \
        curl \
        findutils \
        git \
        jq \
        gzip \
        lbzip2 \
        libatomic1 \
        libgomp1 \
        libicu76 \
        libnss-wrapper \
        libssl3t64 \
        openssh-client \
        procps \
        ripgrep \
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
    install -d -m 0755 \
        -o "$USER_UID" -g "$USER_GID" \
        /home/node /home/node/.paseo /home/node/agent-cli /home/node/extra-tools /home/node/pythonlib /home/node/uvenvs /workspace

COPY --from=paseo-builder /opt/paseo/ /opt/paseo/

# 使用仓库根目录作为构建上下文，直接复用已有 Agent CLI 管理入口
COPY --chmod=755 common/ /usr/local/lib/container-common/
COPY common/profile.sh /etc/profile.d/container-common.sh
COPY --chmod=755 paseo/entrypoint.sh /usr/local/lib/paseo/entrypoint.sh
COPY paseo/plugins.mjs /usr/local/lib/paseo/plugins.mjs

# 检查最终运行环境能加载原生终端模块；CLI 版本由 CI 验证
RUN node -e "require('/opt/paseo/node_modules/node-pty')"

ENV HOME=/home/node \
    PATH="/opt/paseo/node_modules/.bin:/tmp/agent-cli/bin:/tmp/extra-tools/bin:/home/node/pythonlib/bin:/home/node/.local/bin:${PATH}" \
    PASEO_HOME=/home/node/.paseo \
    PASEO_LISTEN=0.0.0.0:6767 \
    PASEO_WEB_UI_ENABLED=true \
    PASEO_LOG_FORMAT=json \
    PASEO_LOG_LEVEL=info \
    CLI_UPDATE_INTERVAL=86400

ENV PIP_TARGET=/home/node/pythonlib \
    PYTHONPATH=/home/node/pythonlib

ENV LD_PRELOAD=libnss_wrapper.so \
    NSS_WRAPPER_PASSWD=/tmp/container-user/passwd \
    NSS_WRAPPER_GROUP=/tmp/container-user/group

USER node

WORKDIR /workspace

EXPOSE 6767

ENTRYPOINT ["/usr/bin/tini", "-g", "--", "/usr/bin/env", "-u", "LD_PRELOAD", "/usr/local/lib/paseo/entrypoint.sh"]

CMD ["/usr/local/bin/node", "/opt/paseo/node_modules/@getpaseo/server/dist/scripts/supervisor-entrypoint.js"]
