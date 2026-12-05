import { access, mkdir, writeFile } from "node:fs/promises";
import { constants, existsSync } from "node:fs";
import { spawnSync } from "node:child_process";
import dns from "node:dns/promises";
import path from "node:path";

const root = process.cwd();
const requireRuntime = (process.env.CODEX_REQUIRE_RUNTIME ?? "true") === "true";
const requireEvaDesign = (process.env.CODEX_REQUIRE_EVA_DESIGN ?? "true") === "true";
const checks = [];
const add = (name, ok, required, details = {}) =>
  checks.push({ name, ok: Boolean(ok), required, ...details });

const nodeMajor = Number(process.versions.node.split(".")[0]);
add("node-22", nodeMajor >= 22, true, { version: process.versions.node });

function commandAvailable(command, args = ["--version"]) {
  const result = spawnSync(command, args, { encoding: "utf8", timeout: 15_000 });
  return {
    ok: result.status === 0,
    output: `${result.stdout ?? ""}${result.stderr ?? ""}`.trim().slice(0, 500),
  };
}

for (const [command, required] of [
  ["git", true],
  ["corepack", false],
  ["pnpm", true],
  ["docker", requireRuntime],
]) {
  const result = commandAvailable(command);
  add(`command-${command}`, result.ok, required, { output: result.output });
}

const docker = commandAvailable("docker", ["info", "--format", "{{.ServerVersion}}"]);
add("docker-running", docker.ok, requireRuntime, { output: docker.output });

let npmDns = false;
let npmDnsError = null;
try {
  await Promise.race([
    dns.lookup("registry.npmjs.org").then(() => {
      npmDns = true;
    }),
    new Promise((_, reject) => setTimeout(() => reject(new Error("timeout")), 8_000)),
  ]);
} catch (error) {
  npmDnsError = error instanceof Error ? error.message : String(error);
}
add("npm-registry-dns", npmDns, true, { error: npmDnsError });

const evaPath = process.env.EVA_REPO_PATH
  ? path.resolve(process.env.EVA_REPO_PATH)
  : path.resolve(root, "../eva-disparador");
let evaLocal = false;
try {
  await access(path.join(evaPath, "src/components/ui"), constants.R_OK);
  await access(path.join(evaPath, "src/styles.css"), constants.R_OK);
  evaLocal = true;
} catch {
  evaLocal = false;
}
const hasEvaCloneCredentials = Boolean(
  process.env.EVA_REPO_URL ||
  ((process.env.GH_TOKEN || process.env.GITHUB_TOKEN) &&
    (process.env.EVA_GITHUB_REPOSITORY || "yattatecnologia-stack/eva-disparador")),
);
add("eva-design-source", evaLocal || hasEvaCloneCredentials, requireEvaDesign, {
  localPath: evaPath,
  localAvailable: evaLocal,
  cloneConfigured: hasEvaCloneCredentials,
});

for (const file of [
  "package.json",
  "pnpm-workspace.yaml",
  "AGENTS.md",
  "CODEX_START_HERE.md",
  "codex/taskboard.yaml",
  "tenants/luto-cruzeiro.json",
  "tenants/celomar-patrimonio.json",
]) {
  add(`file-${file}`, existsSync(path.join(root, file)), true);
}

const blockers = checks.filter((item) => item.required && !item.ok);
const warnings = checks.filter((item) => !item.required && !item.ok);
const report = {
  product: "YATTA_SUPER_GESTOR",
  version: "3.0.0",
  generatedAt: new Date().toISOString(),
  requireRuntime,
  requireEvaDesign,
  ready: blockers.length === 0,
  blockers,
  warnings,
  checks,
};
await mkdir(path.join(root, "validation"), { recursive: true });
await writeFile(
  path.join(root, "validation/codex-preflight.json"),
  `${JSON.stringify(report, null, 2)}\n`,
);
console.log(JSON.stringify(report, null, 2));
if (!report.ready) process.exit(1);
