#!/usr/bin/env node
import { createHash } from "node:crypto";
import { existsSync, mkdirSync, readFileSync, statSync, writeFileSync } from "node:fs";
import { execFileSync } from "node:child_process";
import path from "node:path";

const root = execFileSync("git", ["rev-parse", "--show-toplevel"], { encoding: "utf8" }).trim();
process.chdir(root);
const sha = execFileSync("git", ["rev-parse", "HEAD"], { encoding: "utf8" }).trim();
const remaining = path.join(".artifacts", "pr156-remaining");
const validateRoot = path.join(".artifacts", "pr156-validate", `full-${sha}`);
const passPath = path.join(validateRoot, "PASS.json");
const supplementalPath = path.join(validateRoot, "supplemental-proof-map.json");
const receiptPath = path.join(remaining, `receipt-${sha}.json`);
const outPath = path.join(remaining, `evidence-pack-${sha}.json`);

function fail(message) {
  console.error(message);
  process.exit(2);
}

if (!existsSync(passPath)) fail(`NO_GO_EVIDENCE_PACK_CERTIFY_PASS_MISSING:${passPath}`);
if (!existsSync(supplementalPath))
  fail(`NO_GO_EVIDENCE_PACK_SUPPLEMENTAL_PROOF_MAP_MISSING:${supplementalPath}`);
if (!existsSync(receiptPath)) fail(`NO_GO_EVIDENCE_PACK_RECEIPT_MISSING:${receiptPath}`);

const pass = JSON.parse(readFileSync(passPath, "utf8"));
const supplemental = JSON.parse(readFileSync(supplementalPath, "utf8"));
const receipt = JSON.parse(readFileSync(receiptPath, "utf8"));
if (pass.status !== "PASS" || pass.headSha !== sha)
  fail("NO_GO_EVIDENCE_PACK_CERTIFY_SHA_OR_STATUS_MISMATCH");
if (
  supplemental.status !== "PASS" ||
  supplemental.headSha !== sha ||
  supplemental.productionMutation !== false ||
  supplemental.externalEffects !== false
) {
  fail("NO_GO_EVIDENCE_PACK_SUPPLEMENTAL_PROOF_MAP_NOT_SAME_SHA_PASS");
}
if (
  receipt.headSha !== sha ||
  receipt.remaining?.databaseResetPgTap !== "PASS" ||
  receipt.remaining?.remainingDomainStatic !== "PASS" ||
  receipt.remaining?.certifyFull !== "PASS"
) {
  fail("NO_GO_EVIDENCE_PACK_REMAINING_RECEIPT_NOT_PASS");
}

const candidates = [
  receiptPath,
  path.join(remaining, "db-reset.log"),
  path.join(remaining, "pgtap.log"),
  path.join(remaining, "domains.log"),
  path.join(remaining, "preflight.log"),
  path.join(remaining, "warmup.log"),
  path.join(remaining, "certify.log"),
  passPath,
  path.join(validateRoot, "preflight.log"),
  path.join(validateRoot, "app-quality.log"),
  path.join(validateRoot, "finance-maximum.log"),
  path.join(validateRoot, "tests-edge.log"),
  path.join(validateRoot, "database.log"),
  path.join(validateRoot, "build-e2e.log"),
  path.join(validateRoot, "P5-status.log"),
  supplementalPath,
];

const sha256 = (bytes) => createHash("sha256").update(bytes).digest("hex");
const tailText = (file) => {
  if (file.endsWith(".json")) return null;
  const text = readFileSync(file, "utf8").replace(/\r\n/g, "\n");
  const tail = text.split("\n").slice(-24).join("\n").trim();
  return tail.slice(-6000) || null;
};
const artifacts = candidates.filter(existsSync).map((file) => {
  const bytes = readFileSync(file);
  return {
    path: file,
    bytes: statSync(file).size,
    sha256: sha256(bytes),
    tail: tailText(file),
  };
});

const required = [
  "app-quality.log",
  "finance-maximum.log",
  "tests-edge.log",
  "database.log",
  "build-e2e.log",
  "PASS.json",
  "supplemental-proof-map.json",
];
for (const name of required) {
  if (!artifacts.some((entry) => entry.path.endsWith(name))) {
    fail(`NO_GO_EVIDENCE_PACK_REQUIRED_LOG_MISSING:${name}`);
  }
}

const normalizedArtifacts =
  artifacts
    .map((entry) => `${entry.path}:${entry.sha256}:${entry.bytes}`)
    .sort()
    .join("\n") + "\n";
const artifactDigest = sha256(Buffer.from(normalizedArtifacts));
const executionId = `local-content-addressed:${sha}:${artifactDigest.slice(0, 16)}`;

const payload = {
  schemaVersion: 3,
  id: "PR156-SAME-SHA-EXECUTED-EVIDENCE-PACK",
  implementationSha: sha,
  status: "EXECUTED_OUTPUTS_COLLECTED_PENDING_LEDGER_RECONCILIATION_AND_SEAL",
  evidenceSource: "LOCAL_CONTENT_ADDRESSED",
  executionId,
  artifactDigest,
  certifyFull: pass,
  remainingReceipt: receipt,
  artifactCount: artifacts.length,
  artifacts,
  productionMutation: false,
  externalEffects: false,
  rule: "This pack records only executed artifacts, hashes and compact log tails. It does not promote any canonical proof ledger to PASS by itself. Ledger closure must map each claimed PASS to these executed outputs and the same implementation SHA before sealing.",
};

mkdirSync(remaining, { recursive: true });
writeFileSync(outPath, `${JSON.stringify(payload, null, 2)}\n`);
console.log(
  `PR156_EVIDENCE_PACK_READY path=${outPath} artifacts=${artifacts.length} sha=${sha} digest=${artifactDigest} execution=${executionId}`,
);
