#!/usr/bin/env node
import { execFileSync, spawnSync } from "node:child_process";
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import path from "node:path";
import process from "node:process";
import { fileURLToPath } from "node:url";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");
const MATRIX = path.join(ROOT, "docs/eden/specs/full-eden-under10/harvest-matrix.json");
const mode = process.argv[2] ?? "check";
const allowed = new Set(["check", "list", "apply-safe"]);
if (!allowed.has(mode)) {
  console.error("usage: materialize-eva-full-eden-harvest.mjs check|list|apply-safe");
  process.exit(64);
}

const run = (cmd, args, opts = {}) => {
  const r = spawnSync(cmd, args, {
    cwd: ROOT,
    encoding: "utf8",
    stdio: opts.capture ? "pipe" : "inherit",
  });
  if (r.status !== 0 && !opts.allowFailure)
    throw new Error(`command_failed:${cmd}:${args.join(" ")}`);
  return r;
};
const capture = (cmd, args) =>
  execFileSync(cmd, args, {
    cwd: ROOT,
    encoding: "utf8",
    stdio: ["ignore", "pipe", "pipe"],
    maxBuffer: 64 * 1024 * 1024,
  }).trim();
const matrix = JSON.parse(readFileSync(MATRIX, "utf8"));
const sources = {
  PR146: { sha: matrix.sources.PR146.headSha, ref: "pull/146/head" },
  PR147: { sha: matrix.sources.PR147.headSha, ref: "pull/147/head" },
};

function objectExists(spec) {
  return spawnSync("git", ["cat-file", "-e", spec], { cwd: ROOT, stdio: "ignore" }).status === 0;
}
function ensureSource(source) {
  if (objectExists(`${source.sha}^{commit}`)) return;
  run("git", ["fetch", "--no-tags", "origin", source.ref], { capture: true, allowFailure: true });
  if (!objectExists(`${source.sha}^{commit}`))
    run("git", ["fetch", "--no-tags", "origin", source.sha], { capture: true, allowFailure: true });
  if (!objectExists(`${source.sha}^{commit}`))
    throw new Error(`NO_GO_FULL_EDEN_HARVEST_SOURCE_UNAVAILABLE:${source.sha}`);
}
function readSource(source, file) {
  ensureSource(source);
  return execFileSync("git", ["show", `${source.sha}:${file}`], {
    cwd: ROOT,
    encoding: null,
    stdio: ["ignore", "pipe", "pipe"],
    maxBuffer: 64 * 1024 * 1024,
  });
}
function expand(source, entry) {
  if (!entry.includes("**")) return [entry];
  const prefix = entry.split("**")[0].replace(/\/$/, "");
  ensureSource(source);
  return capture("git", ["ls-tree", "-r", "--name-only", source.sha, "--", prefix])
    .split("\n")
    .map((x) => x.trim())
    .filter(Boolean);
}
function isPath(value) {
  return (
    typeof value === "string" &&
    (value.includes("/") || /^[A-Za-z0-9_.-]+\.[A-Za-z0-9]+$/.test(value))
  );
}
function collect() {
  const rows = [];
  for (const [laneName, lane] of Object.entries(matrix)) {
    if (!laneName.startsWith("lane") || typeof lane !== "object") continue;
    for (const [bucket, entries] of Object.entries(lane)) {
      if (!Array.isArray(entries)) continue;
      let sourceKey = null;
      if (bucket.includes("PR146")) sourceKey = "PR146";
      if (bucket.includes("PR147")) sourceKey = "PR147";
      if (!sourceKey) continue;
      for (const entry of entries.filter(isPath)) {
        for (const file of expand(sources[sourceKey], entry))
          rows.push({ lane: laneName, bucket, sourceKey, file });
      }
    }
  }
  const seen = new Set();
  return rows.filter((row) => {
    const k = `${row.sourceKey}:${row.file}`;
    if (seen.has(k)) return false;
    seen.add(k);
    return true;
  });
}

const rows = collect();
let exact = 0,
  absent = 0,
  divergent = 0,
  w0Gated = 0,
  applied = 0;
const findings = [];
for (const row of rows) {
  const source = sources[row.sourceKey];
  if (!objectExists(`${source.sha}:${row.file}`)) {
    findings.push(`SOURCE_MISSING:${row.sourceKey}:${row.file}`);
    continue;
  }
  const target = path.join(ROOT, row.file);
  const sourceBytes = readSource(source, row.file);
  if (existsSync(target)) {
    const current = readFileSync(target);
    if (Buffer.compare(current, sourceBytes) === 0) {
      exact++;
      continue;
    }
    divergent++;
    findings.push(`TINY_ADAPT_REQUIRED:${row.lane}:${row.sourceKey}:${row.file}`);
    continue;
  }
  if (row.file.startsWith("supabase/migrations/")) {
    w0Gated++;
    findings.push(`W0_MIGRATION_RECONCILIATION_REQUIRED:${row.lane}:${row.sourceKey}:${row.file}`);
    continue;
  }
  absent++;
  if (mode === "apply-safe") {
    mkdirSync(path.dirname(target), { recursive: true });
    writeFileSync(target, sourceBytes);
    applied++;
    console.log(`HARVEST_APPLIED:${row.lane}:${row.sourceKey}:${row.file}`);
  }
}

console.log(`HARVEST_CANDIDATES:${rows.length}`);
console.log(`ALREADY_EXACT:${exact}`);
console.log(`ABSENT_SAFE:${absent}`);
console.log(`TINY_ADAPT_REQUIRED:${divergent}`);
console.log(`W0_MIGRATION_GATED:${w0Gated}`);
console.log(`APPLIED:${applied}`);
if (mode === "list" || findings.length) for (const f of findings) console.log(f);
if (findings.some((f) => f.startsWith("SOURCE_MISSING:"))) process.exit(2);
if (mode === "check") console.log("RESULT:EVA_FULL_EDEN_HARVEST_CHECK_PASS");
if (mode === "apply-safe") console.log("RESULT:EVA_FULL_EDEN_SAFE_HARVEST_MATERIALIZED");
