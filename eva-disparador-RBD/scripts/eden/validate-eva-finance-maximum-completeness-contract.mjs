#!/usr/bin/env node
import { existsSync, readFileSync } from "node:fs";
import { execFileSync } from "node:child_process";
import path from "node:path";
import process from "node:process";
import { fileURLToPath } from "node:url";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");
const SPEC = "docs/eden/specs/full-eden-under10/financial-maximum-completeness-20260820.json";
const LEDGER = "docs/eden/evidence/full-eden-under10/FINANCE-MAXIMUM-COMPLETENESS-PROOF.json";
const RUNNER = "scripts/eden/eva-finance-maximum-completeness-under5.sh";
const RUNTIME_TEST = "supabase/tests/database/eva_finance_maximum_runtime.test.sql";

const fail = (message, code = 1) => {
  console.error(message);
  process.exit(code);
};
const load = (relative) => {
  const file = path.join(ROOT, relative);
  if (!existsSync(file)) fail(`NO_GO_FINANCE_MAXIMUM_FILE_MISSING:${relative}`, 2);
  return JSON.parse(readFileSync(file, "utf8"));
};

const spec = load(SPEC);
const ledger = load(LEDGER);
const strict = process.argv.includes("--require-pass");

if (spec.status !== "MANDATORY_FOR_PR156_FINAL") fail("NO_GO_FINANCE_MAXIMUM_SPEC_STATUS", 3);
if (spec.singleLedgerAuthority !== "FINANCE_V11" || spec.externalMoneyEffects !== false)
  fail("NO_GO_FINANCE_MAXIMUM_SINGLE_LEDGER_OR_EFFECT_BOUNDARY", 3);
if (spec.paymentExecution !== "BLOCKED" || spec.realSettlement !== "BLOCKED")
  fail("NO_GO_FINANCE_MAXIMUM_SETTLEMENT_BOUNDARY", 3);

const required = spec.requiredProofs ?? [];
if (required.length !== 19) fail(`NO_GO_FINANCE_MAXIMUM_PROOF_COUNT:${required.length}`, 4);
if (
  ledger.contract !== SPEC ||
  ledger.externalMoneyEffects !== false ||
  ledger.productionMutation !== false
)
  fail("NO_GO_FINANCE_MAXIMUM_LEDGER_BOUNDARY", 4);
if (!existsSync(path.join(ROOT, RUNNER))) fail("NO_GO_FINANCE_MAXIMUM_RUNNER_MISSING", 4);
for (const test of [RUNTIME_TEST]) {
  if (!existsSync(path.join(ROOT, test)))
    fail(`NO_GO_FINANCE_MAXIMUM_RUNTIME_TEST_MISSING:${test}`, 4);
}

for (const proofId of required) {
  const observed = ledger.observed?.[proofId];
  if (!observed) fail(`NO_GO_FINANCE_MAXIMUM_LEDGER_SLOT_MISSING:${proofId}`, 5);
  if (!ledger.directProofMap?.[proofId])
    fail(`NO_GO_FINANCE_MAXIMUM_DIRECT_MAP_MISSING:${proofId}`, 5);
  const direct = ledger.directProofMap[proofId];
  if (direct.kind !== "DATABASE_RUNTIME")
    fail(`NO_GO_FINANCE_MAXIMUM_NON_RUNTIME_PROOF:${proofId}:${direct.kind}`, 5);
  if (!Array.isArray(direct.tests) || direct.tests.length === 0)
    fail(`NO_GO_FINANCE_MAXIMUM_DIRECT_TESTS_MISSING:${proofId}`, 5);
  for (const test of direct.tests) {
    if (!test.startsWith("supabase/tests/database/") || !existsSync(path.join(ROOT, test)))
      fail(`NO_GO_FINANCE_MAXIMUM_DIRECT_TEST_INVALID:${proofId}:${test}`, 5);
  }
}

const declaredSuites = new Set(ledger.requiredDatabaseSuites ?? []);
for (const proofId of required) {
  for (const test of ledger.directProofMap[proofId].tests) {
    if (!declaredSuites.has(test))
      fail(`NO_GO_FINANCE_MAXIMUM_SUITE_NOT_DECLARED:${proofId}:${test}`, 5);
  }
}

if (strict) {
  const head = execFileSync("git", ["rev-parse", "HEAD"], { cwd: ROOT, encoding: "utf8" }).trim();
  if (ledger.status !== "PASS") fail(`NO_GO_FINANCE_MAXIMUM_LEDGER_NOT_PASS:${ledger.status}`, 6);
  if (ledger.sealedHeadSha !== head)
    fail(`NO_GO_FINANCE_MAXIMUM_LEDGER_SHA_MISMATCH:${ledger.sealedHeadSha}:${head}`, 6);
  for (const proofId of required) {
    if (ledger.observed?.[proofId] !== "PASS")
      fail(`NO_GO_FINANCE_MAXIMUM_PROOF_NOT_PASS:${proofId}:${ledger.observed?.[proofId]}`, 6);
  }
  const evidence = ledger.evidence ?? {};
  for (const key of ["database", "directedRunner", "fullReceipt"]) {
    if (!evidence[key]) fail(`NO_GO_FINANCE_MAXIMUM_EVIDENCE_MISSING:${key}`, 6);
  }
}

console.log(
  strict
    ? "EVA_FINANCE_MAXIMUM_COMPLETENESS_PROOF_PASS"
    : "EVA_FINANCE_MAXIMUM_COMPLETENESS_CONTRACT_READY_FOR_SAME_SHA_EXECUTION",
);
console.log(`FINANCE_MAXIMUM_REQUIRED_PROOFS:${required.length}`);
console.log("FINANCE_MAXIMUM_PROOF_STANDARD:DATABASE_RUNTIME_ONLY");
console.log("SINGLE_LEDGER:FINANCE_V11");
console.log("EXTERNAL_MONEY_EFFECTS:false");
