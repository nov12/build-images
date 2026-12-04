const { readFileSync, writeFileSync } = require('node:fs');

const startupAccess = 'apps/server/src/startupAccess.ts';
const serviceOutput = readFileSync(startupAccess, 'utf8');
const serviceGuard = 'if (!options.serviceManaged) {';
const containerGuard = 'if (!options.serviceManaged && process.env.T3CODE_PRINT_STARTUP_PAIRING === "1") {';

// Use the upstream background-service output for container logs by default.
if (serviceOutput.includes(containerGuard)) process.exit(0);
if (serviceOutput.split(serviceGuard).length === 2) {
  writeFileSync(startupAccess, serviceOutput.replace(serviceGuard, containerGuard));
  process.exit(0);
}

// Older releases issue the credential directly during startup.
const startupFile = 'apps/server/src/serverRuntimeStartup.ts';
const startup = readFileSync(startupFile, 'utf8');
const optInGuard = 'if (process.env.T3CODE_PRINT_STARTUP_PAIRING !== "1") {';
if (startup.includes(optInGuard)) process.exit(0);
const credentials = [...startup.matchAll(/^( +)(const accessInfo = yield\* issueHeadlessServeAccessInfo\(\);)$/gm)];
if (credentials.length !== 1) {
  throw new Error('Could not locate the T3 Code startup pairing output');
}
const [credentialLine, indent, issueCredential] = credentials[0];
const startupOutput = [
  optInGuard,
  '  yield* runStartupPhase(',
  '    "headless.output",',
  '    Console.log("T3 Code server is ready.\\nRun `t3 pair` on this machine to connect a device."),',
  '  );',
  '  return;',
  '}',
  issueCredential,
].map((line) => indent + line).join('\n');
writeFileSync(startupFile, startup.replace(credentialLine, startupOutput));
