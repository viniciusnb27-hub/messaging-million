#!/usr/bin/env node
import { createHash } from "node:crypto";
import { existsSync, readFileSync } from "node:fs";
import { execFileSync, spawnSync } from "node:child_process";
import path from "node:path";
import process from "node:process";
import { fileURLToPath } from "node:url";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");
const EVIDENCE = path.join(
  ROOT,
  "docs/eden/evidence/EDEN-EVA-FULL-EDEN-PREBUILD-CERTIFICATION.json",
);
const MACHINE = path.join(
  ROOT,
  "docs/eden/specs/full-eden-under10/pr156-final-5min-execution-20260819.json",
);
const SOL_RECON = path.join(
  ROOT,
  "docs/eden/evidence/PR156-SOL-COORDINATION-RECONCILIATION-20260820.json",
);
const LEGACY = path.join(ROOT, "scripts/eden/verify-eva-full-eden-under10-seal.mjs");

const fail = (message, code = 1) => {
  console.error(message);
  process.exit(code);
};
const load = (file) => JSON.parse(readFileSync(file, "utf8"));
const sha256 = (bytes) => createHash("sha256").update(bytes).digest("hex");

for (const file of [EVIDENCE, MACHINE, SOL_RECON, LEGACY]) {
  if (!existsSync(file)) fail(`NO_GO_PR156_SEAL_V2_INPUT_MISSING:${file}`, 2);
}

const evidence = load(EVIDENCE);
const machine = load(MACHINE);
const sol = load(SOL_RECON);

if (machine.status !== "FINAL_EXECUTION_AUTHORITY") fail("NO_GO_PR156_SEAL_V2_AUTHORITY", 3);
if (machine.targets?.finalAggregateCertificationHardCeilingSeconds !== 600)
  fail("NO_GO_PR156_SEAL_V2_CERTIFY_BUDGET", 3);
if (machine.targets?.finalSealAndDriftHardCeilingSeconds !== 300)
  fail("NO_GO_PR156_SEAL_V2_SEAL_BUDGET", 3);
if (machine.targets?.desiredCeilingSeconds !== 1200) fail("NO_GO_PR156_SEAL_V2_SESSION_BUDGET", 3);
if (machine.targets?.timeBudgetMayWeakenTests !== false)
  fail("NO_GO_PR156_SEAL_V2_TIME_WEAKENING", 3);
if (machine.agents?.coordinator !== "SOL" || machine.agents?.solIsMandatoryProofLane !== false) {
  fail("NO_GO_PR156_SEAL_V2_SOL_MACHINE_POLICY", 4);
}
if (
  sol.status !== "CANONICAL_RECONCILIATION" ||
  sol.rule?.solCoordinatesFinalExecution !== true ||
  sol.rule?.solIsMandatoryProofLane !== false ||
  sol.rule?.solDeepEscalationIsRequiredForPass !== false ||
  sol.externalEffects !== false
) {
  fail("NO_GO_PR156_SEAL_V2_SOL_RECONCILIATION", 4);
}

if (!evidence.sealedHeadSha || !/^[0-9a-f]{40}$/.test(evidence.sealedHeadSha)) {
  fail("NO_GO_PR156_SEAL_V2_SEALED_HEAD_INVALID", 5);
}
let currentHead;
try {
  currentHead = execFileSync("git", ["rev-parse", "HEAD"], { cwd: ROOT, encoding: "utf8" }).trim();
  execFileSync("git", ["cat-file", "-e", `${evidence.sealedHeadSha}^{commit}`], {
    cwd: ROOT,
    stdio: "ignore",
  });
} catch {
  fail("NO_GO_PR156_SEAL_V2_GIT_HEAD_RESOLUTION", 5);
}
if (currentHead !== evidence.sealedHeadSha) {
  const changed = execFileSync(
    "git",
    ["diff", "--name-only", `${evidence.sealedHeadSha}..${currentHead}`],
    {
      cwd: ROOT,
      encoding: "utf8",
    },
  )
    .split("\n")
    .map((x) => x.trim())
    .filter(Boolean);
  const forbidden = changed.filter((p) => !p.startsWith("docs/eden/evidence/"));
  if (forbidden.length) {
    fail(`NO_GO_PR156_SEAL_V2_NON_EVIDENCE_DRIFT:${forbidden.join(",")}`, 5);
  }
}

const precert = evidence.fullPrecertificationRun ?? {};
const source = precert.evidenceSource ?? "GITHUB_ACTIONS";
if (!(machine.sameSha?.acceptedPrecertificationEvidenceSources ?? []).includes(source)) {
  fail(`NO_GO_PR156_SEAL_V2_EVIDENCE_SOURCE:${source}`, 6);
}

if (source === "LOCAL_CONTENT_ADDRESSED") {
  if (!precert.executionId || !precert.artifactDigest || !precert.evidencePackPath) {
    fail("NO_GO_PR156_SEAL_V2_LOCAL_PROVENANCE_INCOMPLETE", 7);
  }
  if (precert.runId !== precert.executionId || precert.artifactId !== precert.evidencePackPath) {
    fail("NO_GO_PR156_SEAL_V2_LOCAL_LEGACY_FIELD_MAPPING", 7);
  }
  const packPath = path.resolve(ROOT, precert.evidencePackPath);
  if (!existsSync(packPath))
    fail(`NO_GO_PR156_SEAL_V2_PACK_MISSING:${precert.evidencePackPath}`, 7);
  const pack = load(packPath);
  if (
    pack.evidenceSource !== "LOCAL_CONTENT_ADDRESSED" ||
    pack.executionId !== precert.executionId ||
    pack.artifactDigest !== precert.artifactDigest ||
    pack.implementationSha !== evidence.sealedHeadSha ||
    pack.productionMutation !== false ||
    pack.externalEffects !== false
  ) {
    fail("NO_GO_PR156_SEAL_V2_LOCAL_PACK_MISMATCH", 8);
  }
  const normalized =
    (pack.artifacts ?? [])
      .map((entry) => `${entry.path}:${entry.sha256}:${entry.bytes}`)
      .sort()
      .join("\n") + "\n";
  const actualDigest = sha256(Buffer.from(normalized));
  if (actualDigest !== pack.artifactDigest) {
    fail(
      `NO_GO_PR156_SEAL_V2_LOCAL_PACK_DIGEST:expected=${pack.artifactDigest}:actual=${actualDigest}`,
      8,
    );
  }
  const supplemental = (pack.artifacts ?? []).find((entry) =>
    entry.path.endsWith("supplemental-proof-map.json"),
  );
  if (!supplemental) fail("NO_GO_PR156_SEAL_V2_SUPPLEMENTAL_PROOF_MAP_NOT_PACKED", 8);
  const supplementalPath = path.resolve(ROOT, supplemental.path);
  if (!existsSync(supplementalPath))
    fail(`NO_GO_PR156_SEAL_V2_SUPPLEMENTAL_PROOF_MAP_MISSING:${supplemental.path}`, 8);
  const supplementalMap = load(supplementalPath);
  if (
    supplementalMap.status !== "PASS" ||
    supplementalMap.headSha !== evidence.sealedHeadSha ||
    supplementalMap.productionMutation !== false ||
    supplementalMap.externalEffects !== false
  ) {
    fail("NO_GO_PR156_SEAL_V2_SUPPLEMENTAL_PROOF_MAP_INVALID", 8);
  }
} else if (source === "GITHUB_ACTIONS") {
  if (!precert.runId || !precert.artifactId || !precert.artifactDigest) {
    fail("NO_GO_PR156_SEAL_V2_GITHUB_PROVENANCE_INCOMPLETE", 9);
  }
} else {
  fail(`NO_GO_PR156_SEAL_V2_UNSUPPORTED_SOURCE:${source}`, 9);
}

const legacy = spawnSync(process.execPath, [LEGACY], { cwd: ROOT, stdio: "inherit" });
if (legacy.status !== 0) process.exit(legacy.status ?? 10);

console.log("EVA_FULL_EDEN_UNDER10_SEAL_V2_PASS");
console.log("SOL_COORDINATOR:true");
console.log("SOL_MANDATORY_PROOF_LANE:false");
console.log(`PRECERTIFICATION_EVIDENCE_SOURCE:${source}`);
console.log(`SEALED_IMPLEMENTATION_SHA:${evidence.sealedHeadSha}`);
console.log(`CURRENT_EVIDENCE_HEAD:${currentHead}`);
console.log(
  `FINAL_AGGREGATE_HARD_CEILING_SECONDS:${machine.targets.finalAggregateCertificationHardCeilingSeconds}`,
);
console.log(`TOTAL_SESSION_DESIRED_CEILING_SECONDS:${machine.targets.desiredCeilingSeconds}`);
