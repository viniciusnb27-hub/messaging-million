#!/usr/bin/env node
import { execFileSync, spawnSync } from "node:child_process";
import { existsSync, readFileSync } from "node:fs";
import path from "node:path";
import process from "node:process";
import { fileURLToPath } from "node:url";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");
const MANIFEST_PATH = path.join(
  ROOT,
  "docs/eden/specs/eva-orchestrator-under10-capsule-20260818.json",
);
const MATERIALIZER = path.join(ROOT, "scripts/eden/materialize-eva-orchestrator-under10.mjs");
const mode = process.argv[2] ?? "check";
const allowedModes = new Set(["check", "apply", "verify", "list"]);

if (!allowedModes.has(mode)) {
  console.error(
    "usage: materialize-eva-orchestrator-under10-postmerge.mjs check|apply|verify|list",
  );
  process.exit(64);
}

// `ab059…` is the immutable commit which squashed PR156 onto main.  It is a
// trusted baseline, rather than a pattern exemption: neither a newer main nor
// an arbitrary branch can become trusted merely by carrying this guard.
const CANONICAL_PR156_POST_SQUASH_SHA = "ab05959f4ec3aae5074d086d3be9a4efa6f1138b";

// The release reconciliation is intentionally content-addressed at path level.
// Keep this list explicit: a new file is a reviewable expansion of release
// authority, never an accidental consequence of a broad `docs/` or `scripts/`
// prefix.  The capsule's normal pre-merge drift protection remains unchanged.
const GOVERNED_PR156_MANUAL_RELEASE_PATHS = new Set([
  ".github/workflows/ci.yml",
  ".github/workflows/deploy-production.yml",
  ".github/workflows/eva-eden-brain-under5-precertify.yml",
  ".github/workflows/eva-orchestrator-under10-precertify.yml",
  "docs/eden/evidence/EDEN-EVA-FULL-EDEN-HIGH-RISK-RULE-PROOF.json",
  "docs/eden/evidence/EDEN-EVA-FULL-EDEN-PREBUILD-CERTIFICATION.json",
  "docs/eden/evidence/EDEN-EVA-ORCHESTRATOR-UNDER10-MATERIALIZATION-SEAL.json",
  "docs/eden/evidence/PR156-PROOF-LEDGER-REALITY-20260820.json",
  "docs/eden/evidence/PR156-REMOTE-MIGRATION-COMMON-VERSIONS-20260820.json",
  "docs/eden/evidence/PR156-REMOTE-MIGRATION-RECONCILIATION-20260820.json",
  "docs/eden/evidence/full-eden-under10/CLINIC-NATIVE-PROOF.json",
  "docs/eden/evidence/full-eden-under10/FINAL-STATE.json",
  "docs/eden/evidence/full-eden-under10/FINANCE-MAXIMUM-COMPLETENESS-PROOF.json",
  "docs/eden/evidence/full-eden-under10/FINANCIAL-INTELLIGENCE-PROOF.json",
  "docs/eden/evidence/full-eden-under10/HOTSPOT-MERGE-LEDGER.json",
  "docs/eden/evidence/full-eden-under10/LANE-LEDGER.json",
  "docs/eden/evidence/full-eden-under10/QA-RESULTS.json",
  "scripts/eden/eva-ci-secret-scan-reconciliation.sh",
  "scripts/eden/eva-pr156-backend-substrate-dry-run.sh",
  "scripts/eden/eva-pr156-codex-validate-only.sh",
  "scripts/eden/eva-pr156-final-static-preflight.mjs",
  "scripts/eden/eva-pr156-post-squash-preparation-only.sh",
  "scripts/eden/eva-pr156-release-control.sh",
  "scripts/eden/eva-pr156-release-head-guard-negative.test.sh",
  "scripts/eden/eva-pr156-release-head-guard.sh",
  "scripts/eden/eva-pr156-remaining-only.sh",
  "scripts/eden/eva-pr156-supplemental-proof-map.mjs",
  "scripts/eden/eva-pr156-ui-release-preflight.sh",
  "scripts/eden/eva-orchestrator-under10-postmerge-final.sh",
  "scripts/eden/materialize-eva-orchestrator-under10-postmerge.mjs",
  "scripts/eden/materialize-eva-orchestrator-under10.mjs",
  "scripts/eden/prepare-pr156-ephemeral-migration-reconciliation.mjs",
  "scripts/eden/run-pr156-reconciled-migration-release.sh",
  "supabase/migrations/20260818190000_eden_runtime_brain.sql",
  "supabase/migrations/20260818191300_eva_eden_agent_context_snapshot.sql",
  "tests/unit/eden-brain-contract.test.ts",
  "tests/unit/eva-pr156-post-squash-capsule-guard.test.mjs",
  "tests/unit/eva-pr156-post-squash-postmerge-final.test.mjs",
  "tests/unit/eva-pr156-precertify-post-squash-guard.test.mjs",
  "tests/unit/eva-pr156-post-squash-release-guard.test.ts",
  "tests/unit/eva-pr156-reconciled-migration-release.test.sh",
  "tests/unit/eva-pr156-remaining-post-squash-guard.test.sh",
  "tests/unit/pr156-ephemeral-migration-reconciliation.test.mjs",
]);

function capture(command, args) {
  return execFileSync(command, args, {
    cwd: ROOT,
    encoding: "utf8",
    stdio: ["ignore", "pipe", "pipe"],
    maxBuffer: 64 * 1024 * 1024,
  }).trim();
}

function run(command, args, options = {}) {
  const result = spawnSync(command, args, {
    cwd: ROOT,
    encoding: "utf8",
    stdio: options.capture ? "pipe" : "inherit",
    env: options.env ?? process.env,
  });
  if (result.status !== 0) {
    const details = options.capture
      ? `:stdout=${result.stdout ?? ""}:stderr=${result.stderr ?? ""}`
      : "";
    throw new Error(
      `NO_GO_UNDER10_POSTMERGE_COMMAND_FAILED:${command}:${args.join(" ")}${details}`,
    );
  }
  return result;
}

function isAncestor(ancestor, descendant) {
  return (
    spawnSync("git", ["merge-base", "--is-ancestor", ancestor, descendant], {
      cwd: ROOT,
      stdio: "ignore",
    }).status === 0
  );
}

function changedPaths(from, to) {
  const raw = capture("git", ["diff", "--name-only", "-z", "--no-ext-diff", `${from}..${to}`]);
  return raw
    .split("\0")
    .map((value) => value.trim())
    .filter(Boolean)
    .sort();
}

function assertOnlyGovernedPr156ReleaseDelta(label, from, to) {
  const changed = changedPaths(from, to);
  const unexpected = changed.filter((file) => !GOVERNED_PR156_MANUAL_RELEASE_PATHS.has(file));
  if (unexpected.length > 0) {
    throw new Error(`NO_GO_CAPSULE_DRIFT:${label}:unexpected=${unexpected.join(",")}`);
  }
  console.log(`EVA_ORCHESTRATOR_UNDER10_${label}_PR156_RELEASE_DELTA_ALLOWED:${changed.length}`);
  for (const file of changed) console.log(`${label}_PATH:${file}`);
}

function assertCanonicalPostSquashBaseline(manifest, head, remoteMain) {
  if (!isAncestor(manifest.base.sha, CANONICAL_PR156_POST_SQUASH_SHA)) {
    throw new Error("NO_GO_CAPSULE_CANONICAL_PR156_BASE_INVALID");
  }
  if (!isAncestor(CANONICAL_PR156_POST_SQUASH_SHA, head)) {
    throw new Error("NO_GO_CAPSULE_HEAD_NOT_BASED_ON_CANONICAL_PR156");
  }
  if (!isAncestor(CANONICAL_PR156_POST_SQUASH_SHA, remoteMain)) {
    throw new Error("NO_GO_CAPSULE_REMOTE_MAIN_NOT_BASED_ON_CANONICAL_PR156");
  }

  assertOnlyGovernedPr156ReleaseDelta("HEAD", CANONICAL_PR156_POST_SQUASH_SHA, head);
  assertOnlyGovernedPr156ReleaseDelta("REMOTE_MAIN", CANONICAL_PR156_POST_SQUASH_SHA, remoteMain);
}

function resolveRemoteMain(manifest) {
  const override = process.env.EVA_UNDER10_REMOTE_MAIN_REF;
  if (override) return capture("git", ["rev-parse", override]);

  run("git", ["fetch", "--no-tags", "origin", manifest.base.branch], {
    capture: true,
  });
  return capture("git", ["rev-parse", `origin/${manifest.base.branch}`]);
}

function validatePostMergeEnvelope() {
  if (!existsSync(MANIFEST_PATH) || !existsSync(MATERIALIZER)) {
    throw new Error("NO_GO_UNDER10_POSTMERGE_REQUIRED_FILE_MISSING");
  }
  const manifest = JSON.parse(readFileSync(MANIFEST_PATH, "utf8"));
  const head = capture("git", ["rev-parse", "HEAD"]);
  const remoteMain = resolveRemoteMain(manifest);

  if (!isAncestor(manifest.base.sha, head)) {
    throw new Error("NO_GO_CAPSULE_BASE_NOT_ANCESTOR_OF_HEAD");
  }
  if (!isAncestor(manifest.base.sha, remoteMain)) {
    throw new Error("NO_GO_CAPSULE_BASE_NOT_ANCESTOR_OF_REMOTE_MAIN");
  }

  assertCanonicalPostSquashBaseline(manifest, head, remoteMain);

  if (remoteMain !== manifest.base.sha && head !== remoteMain) {
    if (!isAncestor(remoteMain, head)) {
      throw new Error(
        `NO_GO_CAPSULE_HEAD_NOT_BASED_ON_REMOTE_MAIN:head=${head}:remote=${remoteMain}`,
      );
    }
    assertOnlyGovernedPr156ReleaseDelta("REMOTE_TO_HEAD", remoteMain, head);
  }

  console.log("EVA_ORCHESTRATOR_UNDER10_POSTMERGE_ENVELOPE_PASS");
  console.log(`BASE:${manifest.base.sha}`);
  console.log(`REMOTE_MAIN:${remoteMain}`);
  console.log(`HEAD:${head}`);
}

try {
  validatePostMergeEnvelope();
  const env = {
    ...process.env,
    EVA_UNDER10_ALLOW_BASE_DRIFT: "1",
    EVA_UNDER10_POST_SQUASH_PATCH_BASE: "1",
  };
  run("node", [MATERIALIZER, mode], { env });
} catch (error) {
  console.error(error instanceof Error ? error.message : String(error));
  process.exit(1);
}
