// @vitest-environment node
import { afterEach, describe as vitestDescribe, expect, it } from "vitest";
import { execFileSync, spawnSync } from "node:child_process";
import {
  mkdtempSync,
  existsSync,
  mkdirSync,
  readFileSync,
  readdirSync,
  rmSync,
  statSync,
  symlinkSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import { skipWithoutPosix } from "../host-capabilities";

const describe = vitestDescribe.skipIf(skipWithoutPosix());

const release = "a".repeat(40);
const prior = "b".repeat(40);
const web = `eva-production-${release.slice(0, 12)}`;
const scheduler = `eva-scheduler-${release.slice(0, 12)}`;
const generation = "r123456-2";
const recreateWeb = `${web}-${generation}`;
const recreateScheduler = `${scheduler}-${generation}`;
const roots: string[] = [];
const script = path.resolve("scripts/deploy-production-vps.sh");

// Exercise the complete production shell with synthetic executables only. No
// Docker daemon, network, credentials or real release paths are reachable.
const executable = `#!${process.execPath}
const fs = require('node:fs');
const path = require('node:path');
const [,, ...args] = process.argv;
const command = path.basename(process.argv[1]);
const root = process.env.FIXTURE_ROOT;
const failure = process.env.FIXTURE_FAILURE;
const sha = process.env.FIXTURE_SHA;
const statePath = path.join(root, 'docker-state.json');
const state = JSON.parse(fs.readFileSync(statePath, 'utf8'));
const save = () => fs.writeFileSync(statePath, JSON.stringify(state));
const fail = point => { if (failure === point) process.exit(42); };
const output = value => process.stdout.write(String(value) + '\\n');
fs.appendFileSync(path.join(root, 'calls.jsonl'), JSON.stringify({command,args}) + '\\n');
if (command === 'flock' || command === 'sleep') process.exit(0);
if (command === 'cat') {
  if (failure === 'proxy-write' && args[0]?.includes('Caddyfile.next.')) {
    process.stdout.write('partial proxy write'); process.exit(42);
  }
  process.stdout.write(fs.readFileSync(args[0] || 0)); process.exit(0);
}
if (command === 'git') {
  if (args.includes('rev-parse')) output(failure === 'sha-drift' ? 'c'.repeat(40) : sha);
  if (args.includes('worktree')) fs.mkdirSync(args.at(-2), {recursive:true});
  process.exit(0);
}
if (command === 'mv') {
  if (args.at(-1).endsWith('/active-release')) fail('state-write');
  fs.renameSync(args.at(-2), args.at(-1)); process.exit(0);
}
if (command === 'curl') {
  fail('public-http');
  fs.writeFileSync(args[args.indexOf('--dump-header') + 1], 'HTTP/2 200\\r\\nx-eva-release: ' + (failure === 'public-sha' ? 'c'.repeat(40) : sha) + '\\r\\n');
  process.exit(0);
}
if (command !== 'docker') process.exit(99);
if (args[0] === 'network' || args[0] === 'update' || args[0] === 'logs') process.exit(0);
if (args[0] === 'image') {
  if (failure === 'image-missing') process.exit(1);
  if (args.includes('--format')) output(args.includes('{{.Id}}') ? 'sha256:' + 'd'.repeat(64) : failure === 'image-drift' ? 'c'.repeat(40) : sha);
  process.exit(0);
}
if (args[0] === 'inspect') {
  const name = args.at(-1);
  if (!(name in state)) process.exit(1);
  if (args.includes('--format')) {
    const format = args[args.indexOf('--format')+1];
    if (format.includes('Health')) {
      const candidate = !process.env.EVA_RUNTIME_RECREATE || name.endsWith(process.env.EVA_RUNTIME_GENERATION);
      const broken = candidate && (failure === 'web-health' && name.startsWith('eva-production-') || failure === 'scheduler-health' && name.startsWith('eva-scheduler-'));
      output(broken ? 'unhealthy' : state[name] ? 'healthy' : 'stopped');
    } else if (format.includes('Running')) output(state[name] ? 'true' : 'false');
    else if (format.includes('Config.Image')) output('eva-web:' + sha);
    else if (format === '{{.Image}}') output('sha256:' + (failure === 'image-id-drift' ? 'e' : 'd').repeat(64));
    else output(failure === 'active-label-drift' ? 'c'.repeat(40) : sha);
  }
  process.exit(0);
}
if (args[0] === 'run') {
  if (args.includes('--name')) {
    const name = args[args.indexOf('--name')+1]; state[name] = true; save(); output(name);
  } else if (args.includes('configcheck')) fail('scheduler-config');
  else if (args.includes('validate')) fail('proxy-validation');
  process.exit(0);
}
if (args[0] === 'exec') {
  if (args.includes('node')) fail('web-readyz');
  if (args.includes('reload')) fail('proxy-reload');
  process.exit(0);
}
if (args[0] === 'stop' || args[0] === 'rm') {
  const name = args.at(-1);
  if (name === 'old-web') fail('old-web-stop');
  if (name === 'stale-web') fail('stale-cleanup');
  state[name] = false; save(); process.exit(0);
}
if (args[0] === 'start') { state[args[1]] = true; save(); process.exit(0); }
if (args[0] === 'ps') {
  const role = args.join(' ').includes('role=scheduler') ? 'scheduler' : 'web';
  Object.keys(state).filter(name => state[name] && (role === 'scheduler' ? name.includes('scheduler') : name.includes('web') || name.startsWith('eva-production-'))).forEach(output);
  process.exit(0);
}
process.exit(99);
`;

function run(
  failure = "",
  sameRelease = false,
  recreate = false,
  generatedActive = false,
  runtimeEnvExtra = "",
) {
  const root = mkdtempSync(path.join(tmpdir(), "eva-forward-only-test-"));
  roots.push(root);
  const bin = path.join(root, "bin");
  const stateDir = path.join(root, "production/releases");
  for (const dir of [bin, stateDir, path.join(root, "app/.git"), path.join(root, "stable-proxy")])
    mkdirSync(dir, { recursive: true });
  for (const name of ["docker", "git", "curl", "flock", "sleep", "mv", "cat"])
    writeFileSync(path.join(bin, name), executable, { mode: 0o700 });
  symlinkSync(process.execPath, path.join(bin, "node"));
  writeFileSync(
    path.join(root, "production/runtime.env"),
    "VITE_SUPABASE_URL=https://synthetic.invalid\nVITE_SUPABASE_PUBLISHABLE_KEY=synthetic-fixture\n" +
      runtimeEnvExtra,
  );
  writeFileSync(path.join(root, "production/scheduler.env"), "OUTBOUND_MESSAGES_ENABLED=false\n");
  const oldWeb = sameRelease ? (generatedActive ? `${web}-r98765-1` : web) : "old-web";
  const oldScheduler = sameRelease
    ? generatedActive
      ? `${scheduler}-r98765-1`
      : scheduler
    : "old-scheduler";
  const proxy = `:3000 {\n reverse_proxy ${oldWeb}:3000\n}\n`;
  writeFileSync(path.join(root, "stable-proxy/Caddyfile"), proxy);
  writeFileSync(path.join(stateDir, "active-release"), sameRelease ? release : prior);
  writeFileSync(path.join(stateDir, "active-container"), oldWeb);
  writeFileSync(path.join(stateDir, "active-scheduler"), oldScheduler);
  writeFileSync(
    path.join(root, "docker-state.json"),
    JSON.stringify({
      [oldWeb]: true,
      [oldScheduler]: true,
      "stale-web": true,
      "evadisparador-production-stable": true,
      ...(failure === "generation-collision" ? { [recreateWeb]: false } : {}),
    }),
  );
  writeFileSync(path.join(root, "calls.jsonl"), "");
  const result = spawnSync("/bin/bash", [script, release], {
    env: {
      PATH: `${bin}:/usr/bin:/bin`,
      EVA_ROOT: root,
      FIXTURE_ROOT: root,
      FIXTURE_FAILURE: failure,
      FIXTURE_SHA: release,
      ...(recreate
        ? {
            EVA_RUNTIME_RECREATE: "true",
            EVA_RUNTIME_GENERATION: generation,
            EVA_RUNTIME_RECREATE_PACKET: Buffer.from(
              JSON.stringify({
                releaseSha: release,
                generation,
                confirmation: "RECREATE_EVA_RUNTIME_SAME_SHA",
                actorUserId: "11111111-1111-4111-8111-111111111111",
                authorizationReference: "synthetic-owner-authorization",
                reason: "Synthetic staged env reload",
                scope: {
                  deploy_application: true,
                  edge_manifest: "pr156_full",
                  apply_migrations: false,
                  preview_migrations: false,
                  deploy_edge_functions: false,
                  mutate_runtime_environment: false,
                  rotate_scheduler_secret: false,
                  retire_private_llm: false,
                  configure_clinic_patient_return: false,
                  activate_aiqfome_catalog_canary: false,
                  activate_patient_registration: false,
                },
              }),
            ).toString("base64"),
          }
        : {}),
    },
    encoding: "utf8",
    timeout: 15_000,
  });
  expect(result.error).toBeUndefined();
  const calls = readFileSync(path.join(root, "calls.jsonl"), "utf8")
    .trim()
    .split("\n")
    .filter(Boolean)
    .map((line) => JSON.parse(line) as { command: string; args: string[] });
  const history = path.join(stateDir, "history");
  const receipts = existsSync(history) ? readdirSync(history) : [];
  const receiptContents = receipts
    .filter((name) => !name.endsWith(".Caddyfile"))
    .map((name) => ({
      text: readFileSync(path.join(history, name), "utf8"),
      mode: statSync(path.join(history, name)).mode & 0o777,
    }));
  return {
    result,
    calls,
    receipts: receiptContents,
    stateDir,
    proxy: readFileSync(path.join(root, "stable-proxy/Caddyfile"), "utf8"),
    initialProxy: proxy,
    state: JSON.parse(readFileSync(path.join(root, "docker-state.json"), "utf8")) as Record<
      string,
      boolean
    >,
  };
}

afterEach(() => {
  for (const root of roots.splice(0)) rmSync(root, { recursive: true, force: true });
});

// Each integration case starts the full shell plus dozens of isolated command
// processes. Keep a bounded per-suite deadline above the child process's 15s
// kill deadline; this does not change any application or browser timeout.
describe("immutable forward-only production deployment", { timeout: 20_000 }, () => {
  it("has valid shell syntax and no automatic rollback handler", () => {
    execFileSync("/bin/bash", ["-n", script]);
    const source = readFileSync(script, "utf8");
    expect(source).not.toContain("trap rollback_failed_deploy");
    expect(source).not.toContain('cat "$proxy_backup" >"$proxy_config"');
    expect(source).not.toContain('docker start "$current_scheduler"');
  });

  it.each([
    "sha-drift",
    "image-drift",
    "web-health",
    "web-readyz",
    "scheduler-config",
    "scheduler-health",
    "proxy-validation",
  ])("preserves current release and stops unpublished candidates on %s", (failure) => {
    const runResult = run(failure);
    expect(runResult.result.status).not.toBe(0);
    expect(runResult.proxy).toBe(runResult.initialProxy);
    expect(runResult.state["old-web"]).toBe(true);
    expect(runResult.state["old-scheduler"]).toBe(true);
    expect(runResult.state[web] ?? false).toBe(false);
    expect(runResult.state[scheduler] ?? false).toBe(false);
    expect(readFileSync(path.join(runResult.stateDir, "active-release"), "utf8")).toBe(prior);
  });

  it.each([
    "proxy-reload",
    "public-http",
    "public-sha",
    "state-write",
    "old-web-stop",
    "stale-cleanup",
  ])("never reverses a started cutover after %s", (failure) => {
    const runResult = run(failure);
    expect(runResult.result.status).not.toBe(0);
    expect(runResult.proxy).toContain(`reverse_proxy ${web}:3000`);
    expect(runResult.state[web]).toBe(true);
    expect(runResult.state[scheduler]).toBe(true);
    expect(runResult.state["old-scheduler"]).toBe(false);
    expect(
      runResult.calls.some(
        (call) =>
          call.command === "docker" && call.args[0] === "start" && call.args[1] === "old-scheduler",
      ),
    ).toBe(false);
    expect(runResult.result.stdout).not.toContain("production now serves");
    expect(
      runResult.receipts.some(
        (receipt) => receipt.text.includes(release) && receipt.mode === 0o600,
      ),
    ).toBe(true);
    if (["proxy-reload", "public-http", "public-sha"].includes(failure))
      expect(readFileSync(path.join(runResult.stateDir, "active-release"), "utf8")).toBe(prior);
  });

  it("treats a partial proxy write as ambiguous cutover, never as safe to stop the candidate", () => {
    const runResult = run("proxy-write");
    expect(runResult.result.status).toBe(42);
    expect(runResult.proxy).toBe("partial proxy write");
    expect(runResult.state[web]).toBe(true);
    expect(runResult.state[scheduler]).toBe(true);
    expect(runResult.state["old-web"]).toBe(true);
    expect(runResult.state["old-scheduler"]).toBe(false);
    expect(readFileSync(path.join(runResult.stateDir, "active-release"), "utf8")).toBe(prior);
    expect(
      runResult.receipts.some(
        (receipt) =>
          receipt.text.includes("public_verified=false") &&
          receipt.text.includes("cutover_committed=true"),
      ),
    ).toBe(true);
  });

  it("completes with exactly the new web/scheduler active and prior artifacts preserved", () => {
    const runResult = run();
    expect(runResult.result.status, runResult.result.stderr).toBe(0);
    expect(readFileSync(path.join(runResult.stateDir, "active-release"), "utf8").trim()).toBe(
      release,
    );
    expect(readFileSync(path.join(runResult.stateDir, "previous-release"), "utf8").trim()).toBe(
      prior,
    );
    expect(runResult.state[web]).toBe(true);
    expect(runResult.state[scheduler]).toBe(true);
    expect(runResult.state["old-web"]).toBe(false);
    expect(runResult.state["old-scheduler"]).toBe(false);
    expect(runResult.state["stale-web"]).toBe(false);
  });

  it.each([
    ["absent", "", "MCP_ENABLED=false"],
    ["false", "MCP_ENABLED=false\n", "MCP_ENABLED=false"],
    ["unexpected", "MCP_ENABLED=yes\n", "MCP_ENABLED=false"],
    ["true", "MCP_ENABLED=true\n", "MCP_ENABLED=true"],
  ])("starts the web candidate with MCP from runtime.env (%s)", (_case, extra, expected) => {
    const runResult = run("", false, false, false, extra);
    expect(runResult.result.status, runResult.result.stderr).toBe(0);
    const webRun = runResult.calls.find(
      (call) => call.command === "docker" && call.args[0] === "run" && call.args.includes(web),
    );
    expect(webRun).toBeDefined();
    const mcp = webRun!.args.filter((arg) => arg.startsWith("MCP_ENABLED="));
    expect(mcp).toEqual([expected]);
  });

  it("does not stop or replace the already active same-SHA pair", () => {
    const runResult = run("", true);
    expect(runResult.result.status).toBe(0);
    expect(runResult.proxy).toBe(runResult.initialProxy);
    expect(runResult.state[web]).toBe(true);
    expect(runResult.state[scheduler]).toBe(true);
    expect(
      runResult.calls.some(
        (call) => call.command === "docker" && ["run", "stop", "rm"].includes(call.args[0]),
      ),
    ).toBe(false);
  });

  it("also keeps the default same-SHA no-op after a generated runtime became active", () => {
    const actual = run("", true, false, true);
    expect(actual.result.status, actual.result.stderr).toBe(0);
    expect(actual.proxy).toBe(actual.initialProxy);
    expect(
      actual.calls.some(
        (call) => call.command === "docker" && ["run", "stop", "rm"].includes(call.args[0]),
      ),
    ).toBe(false);
  });

  it("recreates a fresh same-SHA pair only with explicit audited app-only authority", () => {
    const actual = run("", true, true);
    expect(actual.result.status, actual.result.stderr).toBe(0);
    expect(actual.state[recreateWeb]).toBe(true);
    expect(actual.state[recreateScheduler]).toBe(true);
    expect(actual.state[web]).toBe(false);
    expect(actual.state[scheduler]).toBe(false);
    expect(actual.proxy).toContain(`reverse_proxy ${recreateWeb}:3000`);
    expect(readFileSync(path.join(actual.stateDir, "active-release"), "utf8").trim()).toBe(release);
    expect(readFileSync(path.join(actual.stateDir, "previous-container"), "utf8").trim()).toBe(web);
    expect(
      actual.calls.some(
        (call) => call.command === "docker" && ["build", "rm"].includes(call.args[0]),
      ),
    ).toBe(false);
    const starts = actual.calls.filter(
      (call) => call.command === "docker" && call.args[0] === "run" && call.args.includes("--name"),
    );
    expect(starts).toHaveLength(2);
    for (const call of starts) expect(call.args).toContain(`com.yatta.eva.release=${release}`);
    expect(
      actual.receipts.some(
        (receipt) =>
          receipt.mode === 0o600 &&
          receipt.text.includes("synthetic-owner-authorization") &&
          receipt.text.includes(generation),
      ),
    ).toBe(true);
  });

  it.each([
    "image-missing",
    "image-drift",
    "active-label-drift",
    "image-id-drift",
    "generation-collision",
  ])("rejects recreation before any container mutation on %s", (failure) => {
    const actual = run(failure, true, true);
    expect(actual.result.status).not.toBe(0);
    expect(actual.proxy).toBe(actual.initialProxy);
    expect(actual.state[web]).toBe(true);
    expect(actual.state[scheduler]).toBe(true);
    expect(
      actual.calls.some(
        (call) =>
          call.command === "docker" &&
          ["build", "run", "stop", "rm", "update", "start"].includes(call.args[0]),
      ),
    ).toBe(false);
  });

  it("rejects recreation for a different active SHA before building or mutation", () => {
    const actual = run("", false, true);
    expect(actual.result.status).not.toBe(0);
    expect(
      actual.calls.some(
        (call) =>
          call.command === "docker" &&
          ["build", "run", "stop", "rm", "update", "start"].includes(call.args[0]),
      ),
    ).toBe(false);
    expect(actual.proxy).toBe(actual.initialProxy);
  });

  it.each(["web-health", "web-readyz", "scheduler-config", "scheduler-health", "proxy-validation"])(
    "preserves the old same-SHA pair before failed recreation cutover: %s",
    (failure) => {
      const actual = run(failure, true, true);
      expect(actual.result.status).not.toBe(0);
      expect(actual.proxy).toBe(actual.initialProxy);
      expect(actual.state[web]).toBe(true);
      expect(actual.state[scheduler]).toBe(true);
      expect(actual.state[recreateWeb] ?? false).toBe(false);
      expect(actual.state[recreateScheduler] ?? false).toBe(false);
    },
  );
});
