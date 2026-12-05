// @vitest-environment node
import { afterEach, describe as vitestDescribe, expect, it } from "vitest";
import { execFileSync, spawnSync } from "node:child_process";
import {
  chmodSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  readdirSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import { skipWithoutPosix } from "../host-capabilities";

const script = path.resolve("scripts/deploy-mobipedidos-web-vps.sh");
const workflow = readFileSync(path.resolve(".github/workflows/deploy-mobipedidos-web.yml"), "utf8");
const traefik = readFileSync(path.resolve("deploy/traefik-mobipedidos-production.yml"), "utf8");
const roots: string[] = [];

afterEach(() => {
  for (const root of roots.splice(0)) rmSync(root, { recursive: true, force: true });
});

vitestDescribe("MobiPedidos web deploy workflow", () => {
  it("publishes only an explicitly confirmed exact SHA of pedidosfreemobi main with green CI", () => {
    expect(workflow).toContain("workflow_dispatch:");
    expect(workflow).not.toMatch(/^\s+(push|pull_request|schedule):/m);
    expect(workflow).toContain('[[ "$SOURCE_SHA" =~ ^[0-9a-f]{40}$ ]]');
    expect(workflow).toContain('test "$CONFIRMATION" = DEPLOY_MOBIPEDIDOS_WEB');
    expect(workflow).toContain("environment: production");
    expect(workflow).toContain("repository: ederson-junior/pedidosfreemobi");
    expect(workflow).toContain("persist-credentials: false");
    expect(workflow).toContain('"Required app validation" "VPS image (EVA)"');
    expect(workflow).toContain("actions/runs?head_sha=${SOURCE_SHA}&event=push");
    expect(workflow).not.toContain("/check-runs");
    expect(workflow).toContain(
      'test "$(gh api "repos/${SOURCE_REPOSITORY}/commits/main" --jq .sha)" = "$SOURCE_SHA"',
    );
    expect(workflow).toContain("HostKeyAlias=eva-production -o StrictHostKeyChecking=yes");
    expect(workflow).toContain("cat scripts/deploy-mobipedidos-web-vps.sh");
  });

  it("never ships the GitHub token to the VPS, only a checksummed bundle", () => {
    const deployStep = workflow.slice(workflow.indexOf("- name: Deploy immutable MobiPedidos web"));
    const remote = deployStep.slice(deployStep.indexOf("{\n"), deployStep.indexOf("| ssh"));
    expect(remote).not.toContain("GH_TOKEN");
    expect(remote).toContain("sha256sum");
    expect(remote).toContain("MOBIPEDIDOS_RELEASE_BUNDLE");
  });

  it("routes pedidos.yattatecnologia.com through Traefik to the stable proxy only", () => {
    expect(traefik).toContain("Host(`pedidos.yattatecnologia.com`)");
    expect(traefik).toContain("certResolver: letsencrypt");
    expect(traefik).toContain("url: http://mobipedidos-production-stable:8080");
    expect(traefik).toContain("redirectScheme:");
  });
});

const describe = vitestDescribe.skipIf(skipWithoutPosix());

// Fake docker/curl/flock/sleep; real git and the real script. No daemon,
// network or real VPS path is reachable.
const fakeTool = `#!${process.execPath}
const fs = require('node:fs');
const path = require('node:path');
const args = process.argv.slice(2);
const command = path.basename(process.argv[1]);
const root = process.env.FIXTURE_ROOT;
const failure = process.env.FIXTURE_FAILURE || '';
const statePath = path.join(root, 'docker-state.json');
const state = JSON.parse(fs.readFileSync(statePath, 'utf8'));
const save = () => fs.writeFileSync(statePath, JSON.stringify(state));
fs.appendFileSync(path.join(root, 'calls.jsonl'), JSON.stringify({ command, args }) + '\\n');
const out = (value) => process.stdout.write(String(value) + '\\n');
if (command === 'flock' || command === 'sleep') process.exit(0);
if (command === 'curl') {
  const proxy = fs.readFileSync(process.env.FIXTURE_PROXY, 'utf8');
  const upstream = (proxy.match(/reverse_proxy ([^:\\s]+):/) || [])[1];
  const release = state.containers[upstream]?.release ?? 'none';
  if (failure === 'public') process.exit(22);
  fs.writeFileSync(args[args.indexOf('--dump-header') + 1], 'HTTP/2 200\\r\\nx-mobipedidos-release: ' + release + '\\r\\n');
  process.exit(0);
}
// docker
const format = args.includes('--format') ? args[args.indexOf('--format') + 1] : '';
const last = args.at(-1);
switch (args[0]) {
  case 'network': process.exit(0);
  case 'image': {
    const image = state.images[last];
    if (!image) process.exit(1);
    if (format.includes('com.yatta.mobipedidos.release')) out(image.release);
    process.exit(0);
  }
  case 'build': {
    const tag = args[args.indexOf('--tag') + 1];
    const label = args.find((arg) => arg.startsWith('com.yatta.mobipedidos.release='));
    const buildArgs = args.filter((arg, index) => args[index - 1] === '--build-arg');
    state.images[tag] = { release: label.split('=')[1], buildArgs };
    save();
    process.exit(0);
  }
  case 'inspect': {
    const container = state.containers[last];
    if (!container) process.exit(1);
    if (format.includes('Health')) out(container.running ? 'healthy' : 'stopped');
    else if (format.includes('State.Running')) out(container.running);
    process.exit(0);
  }
  case 'run': {
    if (args.includes('--rm')) process.exit(0);
    const name = args[args.indexOf('--name') + 1];
    const image = args.find((arg) => arg.startsWith('mobipedidos-web:') || arg.startsWith('caddy:'));
    state.containers[name] = { running: true, image, release: state.images[image]?.release ?? null };
    save();
    process.exit(0);
  }
  case 'exec': {
    if (args.includes('wget') || args.some((arg) => arg.includes('wget'))) {
      if (failure === 'candidate') process.exit(1);
    }
    process.exit(0);
  }
  case 'stop': state.containers[last].running = false; save(); process.exit(0);
  case 'start': state.containers[last].running = true; save(); process.exit(0);
  case 'rm': delete state.containers[last]; save(); process.exit(0);
  case 'update': case 'logs': process.exit(0);
  case 'ps': {
    for (const [name, container] of Object.entries(state.containers)) {
      if (container.running && container.image?.startsWith('mobipedidos-web:')) out(name);
    }
    process.exit(0);
  }
}
process.exit(0);
`;

function git(cwd: string, ...args: string[]) {
  return execFileSync("git", args, {
    cwd,
    encoding: "utf8",
    env: {
      ...process.env,
      GIT_AUTHOR_NAME: "t",
      GIT_AUTHOR_EMAIL: "t@t",
      GIT_COMMITTER_NAME: "t",
      GIT_COMMITTER_EMAIL: "t@t",
    },
  }).trim();
}

function fixture(
  buildEnv = "VITE_SUPABASE_URL=https://cuzhggjtfamlhdvbzafj.supabase.co\nVITE_SUPABASE_PUBLISHABLE_KEY=sb_publishable_test\n",
) {
  const root = mkdtempSync(path.join(tmpdir(), "mobipedidos-deploy-"));
  roots.push(root);
  const bin = path.join(root, "bin");
  const mpRoot = path.join(root, "mp");
  const source = path.join(root, "source");
  mkdirSync(bin);
  mkdirSync(path.join(mpRoot, "production"), { recursive: true });
  mkdirSync(path.join(source, "deploy", "vps"), { recursive: true });
  for (const tool of ["docker", "curl", "flock", "sleep"]) {
    writeFileSync(path.join(bin, tool), fakeTool);
    chmodSync(path.join(bin, tool), 0o755);
  }
  writeFileSync(
    path.join(root, "docker-state.json"),
    JSON.stringify({ images: {}, containers: {} }),
  );
  writeFileSync(path.join(root, "calls.jsonl"), "");
  writeFileSync(path.join(mpRoot, "production", "build.env"), buildEnv);
  git(root, "init", "-q", "-b", "main", source);
  writeFileSync(path.join(source, "deploy", "vps", "Dockerfile"), "FROM scratch\n");
  git(source, "add", ".");
  git(source, "commit", "-q", "-m", "first");
  const first = git(source, "rev-parse", "HEAD");
  writeFileSync(path.join(source, "README.md"), "second\n");
  git(source, "add", ".");
  git(source, "commit", "-q", "-m", "second");
  const second = git(source, "rev-parse", "HEAD");

  const deploy = (sha: string, failure = "") => {
    // The workflow bundles main at exactly the requested SHA.
    git(source, "update-ref", "refs/heads/main", sha);
    const bundleDir = path.join(mpRoot, "releases", `.bundle-${sha.slice(0, 8)}${Date.now()}`);
    mkdirSync(bundleDir, { recursive: true });
    const bundle = path.join(bundleDir, "source.bundle");
    git(source, "bundle", "create", bundle, "refs/heads/main");
    const result = spawnSync("/bin/bash", [script, sha], {
      encoding: "utf8",
      env: {
        PATH: `${bin}:${process.env.PATH}`,
        HOME: root,
        FIXTURE_ROOT: root,
        FIXTURE_FAILURE: failure,
        FIXTURE_PROXY: path.join(mpRoot, "stable-proxy", "Caddyfile"),
        MOBIPEDIDOS_ROOT: mpRoot,
        MOBIPEDIDOS_RELEASE_BUNDLE: bundle,
        GIT_CONFIG_GLOBAL: "/dev/null",
      },
    });
    const state = JSON.parse(readFileSync(path.join(root, "docker-state.json"), "utf8"));
    const stateDir = path.join(mpRoot, "production", "state");
    const read = (name: string) => {
      try {
        return readFileSync(path.join(stateDir, name), "utf8").trim();
      } catch {
        return null;
      }
    };
    const receipts = () => {
      try {
        return readdirSync(path.join(stateDir, "history")).filter((name) =>
          name.endsWith(".failed-forward-only"),
        );
      } catch {
        return [];
      }
    };
    return { result, state, read, receipts };
  };
  return { first, second, deploy, root };
}

const web = (sha: string) => `mobipedidos-web-${sha.slice(0, 12)}`;

describe("deploy-mobipedidos-web-vps.sh", () => {
  it("first publication builds the SHA image, creates the stable proxy and records the release", () => {
    const { first, deploy } = fixture();
    const run = deploy(first);
    expect(run.result.status, run.result.stderr).toBe(0);
    expect(run.state.images[`mobipedidos-web:${first}`].release).toBe(first);
    expect(run.state.images[`mobipedidos-web:${first}`].buildArgs).toContain(
      "VITE_SUPABASE_URL=https://cuzhggjtfamlhdvbzafj.supabase.co",
    );
    expect(run.state.containers[web(first)].running).toBe(true);
    expect(run.state.containers["mobipedidos-production-stable"].running).toBe(true);
    expect(run.read("active-release")).toBe(first);
  });

  it("moves forward to a descendant SHA and stops the previous web", () => {
    const { first, second, deploy } = fixture();
    expect(deploy(first).result.status).toBe(0);
    const run = deploy(second);
    expect(run.result.status, run.result.stderr).toBe(0);
    expect(run.read("active-release")).toBe(second);
    expect(run.read("previous-release")).toBe(first);
    expect(run.state.containers[web(second)].running).toBe(true);
    expect(run.state.containers[web(first)].running).toBe(false);
  });

  it("refuses to roll back to an older SHA", () => {
    const { first, second, deploy } = fixture();
    expect(deploy(first).result.status).toBe(0);
    expect(deploy(second).result.status).toBe(0);
    const run = deploy(first);
    expect(run.result.status).not.toBe(0);
    expect(run.read("active-release")).toBe(second);
    expect(run.state.containers[web(second)].running).toBe(true);
  });

  it("is a no-op for the already active SHA", () => {
    const { first, deploy } = fixture();
    expect(deploy(first).result.status).toBe(0);
    const run = deploy(first);
    expect(run.result.status).toBe(0);
    expect(run.result.stdout).toContain("already active");
  });

  it.each([
    [
      "the retired project",
      "VITE_SUPABASE_URL=https://dxjdkzkxogwycvsicigm.supabase.co\nVITE_SUPABASE_PUBLISHABLE_KEY=sb_publishable_x\n",
    ],
    [
      "a secret key",
      "VITE_SUPABASE_URL=https://cuzhggjtfamlhdvbzafj.supabase.co\nVITE_SUPABASE_PUBLISHABLE_KEY=sb_secret_x\n",
    ],
    ["a missing key", "VITE_SUPABASE_URL=https://cuzhggjtfamlhdvbzafj.supabase.co\n"],
  ])("refuses a build env with %s before touching Docker", (_case, env) => {
    const { first, deploy, root } = fixture(env);
    const run = deploy(first);
    expect(run.result.status).not.toBe(0);
    const calls = readFileSync(path.join(root, "calls.jsonl"), "utf8");
    expect(calls).not.toContain('"build"');
    expect(calls).not.toContain('"run"');
  });

  it("stops an unhealthy candidate before cutover and leaves the active release untouched", () => {
    const { first, second, deploy } = fixture();
    expect(deploy(first).result.status).toBe(0);
    const run = deploy(second, "candidate");
    expect(run.result.status).not.toBe(0);
    expect(run.read("active-release")).toBe(first);
    expect(run.state.containers[web(second)].running).toBe(false);
    expect(run.state.containers[web(first)].running).toBe(true);
    expect(run.receipts()).toHaveLength(1);
  });

  it("records a forward-fix receipt when the public proof fails after cutover", () => {
    const { first, second, deploy } = fixture();
    expect(deploy(first).result.status).toBe(0);
    const run = deploy(second, "public");
    expect(run.result.status).not.toBe(0);
    expect(run.read("active-release")).toBe(first);
    // The route already points forward; the candidate keeps serving.
    expect(run.state.containers[web(second)].running).toBe(true);
    expect(run.receipts()).toHaveLength(1);
  });
});
