#!/usr/bin/env node
import { createHash } from "node:crypto";
import { existsSync, readFileSync } from "node:fs";
import path from "node:path";
import process from "node:process";
import { fileURLToPath } from "node:url";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");
const EVIDENCE = path.join(
  ROOT,
  "docs/eden/evidence/EDEN-EVA-FULL-EDEN-PREBUILD-CERTIFICATION.json",
);
const PROJECT = path.join(ROOT, "docs/eden/specs/eva-full-eden-under10-project-20260818.json");
const COVERAGE = path.join(ROOT, "docs/eden/specs/full-eden-under10/coverage-matrix.json");
const HIGH_RISK = path.join(
  ROOT,
  "docs/eden/specs/full-eden-under10/high-risk-business-rules.json",
);
const HIGH_RISK_PROOF = path.join(
  ROOT,
  "docs/eden/evidence/EDEN-EVA-FULL-EDEN-HIGH-RISK-RULE-PROOF.json",
);
const CLINIC = path.join(ROOT, "docs/eden/specs/full-eden-under10/clinic-native.json");
const CLINIC_PROOF = path.join(
  ROOT,
  "docs/eden/evidence/full-eden-under10/CLINIC-NATIVE-PROOF.json",
);
const FINANCIAL = path.join(ROOT, "docs/eden/specs/full-eden-under10/financial-intelligence.json");
const FINANCIAL_PROOF = path.join(
  ROOT,
  "docs/eden/evidence/full-eden-under10/FINANCIAL-INTELLIGENCE-PROOF.json",
);
const FINANCE_MAXIMUM = path.join(
  ROOT,
  "docs/eden/specs/full-eden-under10/financial-maximum-completeness-20260820.json",
);
const FINANCE_MAXIMUM_PROOF = path.join(
  ROOT,
  "docs/eden/evidence/full-eden-under10/FINANCE-MAXIMUM-COMPLETENESS-PROOF.json",
);

const fail = (message, code = 1) => {
  console.error(message);
  process.exit(code);
};
const sha256 = (buffer) => createHash("sha256").update(buffer).digest("hex");
const load = (file) => JSON.parse(readFileSync(file, "utf8"));

for (const file of [
  EVIDENCE,
  PROJECT,
  COVERAGE,
  HIGH_RISK,
  HIGH_RISK_PROOF,
  CLINIC,
  CLINIC_PROOF,
  FINANCIAL,
  FINANCIAL_PROOF,
  FINANCE_MAXIMUM,
  FINANCE_MAXIMUM_PROOF,
]) {
  if (!existsSync(file)) fail(`NO_GO_FULL_EDEN_SEAL_INPUT_MISSING:${file}`, 2);
}

const evidence = load(EVIDENCE);
const project = load(PROJECT);
const coverage = load(COVERAGE);
const highRisk = load(HIGH_RISK);
const highRiskProof = load(HIGH_RISK_PROOF);
const clinic = load(CLINIC);
const clinicProof = load(CLINIC_PROOF);
const financial = load(FINANCIAL);
const financialProof = load(FINANCIAL_PROOF);
const financeMaximum = load(FINANCE_MAXIMUM);
const financeMaximumProof = load(FINANCE_MAXIMUM_PROOF);

if (evidence.status !== "SEALED_FULL_EDEN_PREBUILD_CERTIFIED") {
  fail(`NO_GO_FULL_EDEN_PREBUILD_NOT_CERTIFIED:${evidence.status}`, 3);
}
if (project.finalDirectExecution?.hardCeilingSeconds !== 600) {
  fail("NO_GO_FULL_EDEN_TIME_BUDGET_CONTRACT_MISMATCH", 4);
}
if (
  evidence.externalEffects !== false ||
  evidence.productionDeploy !== false ||
  evidence.remoteMigrationApply !== false ||
  evidence.productionAgentBindingMutation !== false
) {
  fail("NO_GO_FULL_EDEN_EXTERNAL_EFFECT_ENABLED", 5);
}

const mandatorySolKeys = Object.keys(evidence.expectedLaneResults ?? {}).filter((key) =>
  key.startsWith("SOL"),
);
if (mandatorySolKeys.length) {
  fail(`NO_GO_FULL_EDEN_SOL_MANDATORY:${mandatorySolKeys.join(",")}`, 5);
}
if (evidence.optionalEscalations?.SOL?.requiredForPass !== false) {
  fail("NO_GO_FULL_EDEN_SOL_POLICY_INVALID", 5);
}
if (
  coverage.solPolicy?.requiredForPass !== false ||
  clinic.execution?.solRequiredForPass !== false
) {
  fail("NO_GO_FULL_EDEN_SOL_REQUIRED_BY_CONTRACT", 5);
}

function assertExactObserved(expectedName, observedName, code) {
  const expected = evidence[expectedName] ?? {};
  const observed = evidence[observedName] ?? {};
  for (const [name, expectedResult] of Object.entries(expected)) {
    const actual = observed[name];
    const allowExternalGate = String(expectedResult).includes("PASS_OR_EXTERNAL_GATE");
    if (actual === "PASS") continue;
    if (allowExternalGate && actual === "EXTERNAL_GATE") continue;
    fail(
      `NO_GO_FULL_EDEN_OBSERVED_RESULT:${observedName}:${name}:expected=${expectedResult}:actual=${actual}`,
      code,
    );
  }
}

assertExactObserved("expectedLaneResults", "observedLaneResults", 6);
assertExactObserved("expectedGlobalGates", "observedGlobalGates", 7);
assertExactObserved("expectedExistingControlProofs", "observedExistingControlProofs", 8);
assertExactObserved("expectedCrossLaneIntegrations", "observedCrossLaneIntegrations", 9);
assertExactObserved("expectedBusinessRuleSuites", "observedBusinessRuleSuites", 10);

for (const [name, value] of Object.entries(evidence.requiredZeros ?? {})) {
  if (value !== 0) fail(`NO_GO_FULL_EDEN_ZERO_NOT_MET:${name}:${value}`, 11);
}

if (!coverage.requiredOutcomes || Object.keys(coverage.requiredOutcomes).length < 58) {
  fail("NO_GO_FULL_EDEN_CANONICAL_OUTCOME_COVERAGE_INCOMPLETE", 12);
}
if (!coverage.businessRuleSuites || Object.keys(coverage.businessRuleSuites).length < 16) {
  fail("NO_GO_FULL_EDEN_BUSINESS_RULE_COVERAGE_INCOMPLETE", 13);
}
if (!coverage.functionalWorkspaces || Object.keys(coverage.functionalWorkspaces).length < 31) {
  fail("NO_GO_FULL_EDEN_FUNCTIONAL_WORKSPACE_COVERAGE_INCOMPLETE", 14);
}
if (
  coverage.requiredOutcomes.CLINIC_SINGLE_CLIENT_IDENTITY == null ||
  coverage.functionalWorkspaces["/cliente/saude"] == null
) {
  fail("NO_GO_FULL_EDEN_CLINIC_COVERAGE_MISSING", 14);
}
if (
  coverage.requiredOutcomes.FINANCIAL_INTELLIGENCE_PLANNING_SIMULATION_READY == null ||
  coverage.functionalWorkspaces["/financeiro/planejamento"] == null
) {
  fail("NO_GO_FULL_EDEN_FINANCIAL_INTELLIGENCE_COVERAGE_MISSING", 14);
}

const highRiskRules = highRisk.rules ?? {};
if (Object.keys(highRiskRules).length < 68) {
  fail("NO_GO_FULL_EDEN_HIGH_RISK_RULE_COVERAGE_INCOMPLETE", 15);
}
if (highRiskProof.status !== "PASS") {
  fail(`NO_GO_FULL_EDEN_HIGH_RISK_RULE_PROOF_NOT_PASS:${highRiskProof.status}`, 16);
}
if (!evidence.sealedHeadSha || highRiskProof.sealedHeadSha !== evidence.sealedHeadSha) {
  fail("NO_GO_FULL_EDEN_HIGH_RISK_RULE_PROOF_SHA_MISMATCH", 17);
}
for (const [ruleId, contract] of Object.entries(highRiskRules)) {
  const actual = highRiskProof.observed?.[ruleId];
  const allowExternalGate = String(contract.expected).includes("PASS_OR_EXTERNAL_GATE");
  if (actual === "PASS") continue;
  if (allowExternalGate && actual === "EXTERNAL_GATE") continue;
  fail(`NO_GO_FULL_EDEN_HIGH_RISK_RULE_NOT_PROVED:${ruleId}:${actual}`, 18);
}

if (clinic.status !== "MANDATORY_PREBUILD_CONTRACT") {
  fail(`NO_GO_FULL_EDEN_CLINIC_CONTRACT_STATUS:${clinic.status}`, 30);
}
if (
  clinic.identity?.canonicalEntity !== "CLIENT" ||
  clinic.identity?.patientIdentityAuthorityForbidden !== true
) {
  fail("NO_GO_FULL_EDEN_CLINIC_IDENTITY_MODEL_INVALID", 30);
}
if (clinic.product?.clinicIsEvaProduct !== true || clinic.product?.agentOwnsClinic !== false) {
  fail("NO_GO_FULL_EDEN_CLINIC_PRODUCT_AUTHORITY_INVALID", 30);
}
if (
  clinic.provider?.frontendDirectProviderCall !== false ||
  clinic.provider?.frontendProviderSecret !== false
) {
  fail("NO_GO_FULL_EDEN_CLINIC_PROVIDER_BOUNDARY_INVALID", 30);
}
if (
  clinic.execution?.clinicDeltaDirectBudgetSeconds > 240 ||
  clinic.execution?.separateFinalExecutionPhase !== false
) {
  fail("NO_GO_FULL_EDEN_CLINIC_EXECUTION_CONTRACT_INVALID", 30);
}
if (clinicProof.status !== "PASS") {
  fail(`NO_GO_FULL_EDEN_CLINIC_PROOF_NOT_PASS:${clinicProof.status}`, 31);
}
if (!evidence.sealedHeadSha || clinicProof.sealedHeadSha !== evidence.sealedHeadSha) {
  fail("NO_GO_FULL_EDEN_CLINIC_PROOF_SHA_MISMATCH", 32);
}
for (const proofId of clinic.mandatoryProofs ?? []) {
  if (clinicProof.observed?.[proofId] !== "PASS") {
    fail(`NO_GO_FULL_EDEN_CLINIC_PROOF_MISSING:${proofId}:${clinicProof.observed?.[proofId]}`, 33);
  }
}

if (financial.status !== "MANDATORY_PREBUILD_CONTRACT") {
  fail(`NO_GO_FULL_EDEN_FINANCIAL_CONTRACT_STATUS:${financial.status}`, 34);
}
if (financial.singleLedger !== "FINANCE_V11" || financial.externalMoneyEffects !== false) {
  fail("NO_GO_FULL_EDEN_FINANCIAL_AUTHORITY_INVALID", 34);
}
if (financial.directExecutionHardCeilingSeconds !== 300) {
  fail("NO_GO_FULL_EDEN_FINANCIAL_UNDER5_CONTRACT_INVALID", 34);
}
if (financialProof.externalMoneyEffects !== false) {
  fail("NO_GO_FULL_EDEN_FINANCIAL_PROOF_EXTERNAL_EFFECT_ENABLED", 35);
}
if (financialProof.status !== "PASS") {
  fail(`NO_GO_FULL_EDEN_FINANCIAL_PROOF_NOT_PASS:${financialProof.status}`, 35);
}
if (!evidence.sealedHeadSha || financialProof.sealedHeadSha !== evidence.sealedHeadSha) {
  fail("NO_GO_FULL_EDEN_FINANCIAL_PROOF_SHA_MISMATCH", 36);
}
for (const proofId of financial.mandatoryProofs ?? []) {
  if (financialProof.observed?.[proofId] !== "PASS") {
    fail(
      `NO_GO_FULL_EDEN_FINANCIAL_PROOF_MISSING:${proofId}:${financialProof.observed?.[proofId]}`,
      37,
    );
  }
}

if (financeMaximum.status !== "MANDATORY_FOR_PR156_FINAL") {
  fail(`NO_GO_FULL_EDEN_FINANCE_MAXIMUM_CONTRACT_STATUS:${financeMaximum.status}`, 38);
}
if (
  financeMaximum.singleLedgerAuthority !== "FINANCE_V11" ||
  financeMaximum.externalMoneyEffects !== false ||
  financeMaximum.paymentExecution !== "BLOCKED" ||
  financeMaximum.realSettlement !== "BLOCKED"
) {
  fail("NO_GO_FULL_EDEN_FINANCE_MAXIMUM_AUTHORITY_INVALID", 38);
}
if (
  financeMaximumProof.externalMoneyEffects !== false ||
  financeMaximumProof.productionMutation !== false
) {
  fail("NO_GO_FULL_EDEN_FINANCE_MAXIMUM_PROOF_EFFECT_BOUNDARY", 39);
}
if (financeMaximumProof.status !== "PASS") {
  fail(`NO_GO_FULL_EDEN_FINANCE_MAXIMUM_PROOF_NOT_PASS:${financeMaximumProof.status}`, 39);
}
if (!evidence.sealedHeadSha || financeMaximumProof.sealedHeadSha !== evidence.sealedHeadSha) {
  fail("NO_GO_FULL_EDEN_FINANCE_MAXIMUM_PROOF_SHA_MISMATCH", 40);
}
for (const proofId of financeMaximum.requiredProofs ?? []) {
  if (financeMaximumProof.observed?.[proofId] !== "PASS") {
    fail(
      `NO_GO_FULL_EDEN_FINANCE_MAXIMUM_PROOF_MISSING:${proofId}:${financeMaximumProof.observed?.[proofId]}`,
      41,
    );
  }
  const direct = financeMaximumProof.directProofMap?.[proofId];
  if (direct?.kind !== "DATABASE_RUNTIME" || !Array.isArray(direct.tests) || !direct.tests.length) {
    fail(`NO_GO_FULL_EDEN_FINANCE_MAXIMUM_DIRECT_RUNTIME_MISSING:${proofId}`, 41);
  }
}
for (const key of ["database", "directedRunner", "fullReceipt"]) {
  if (!financeMaximumProof.evidence?.[key]) {
    fail(`NO_GO_FULL_EDEN_FINANCE_MAXIMUM_EVIDENCE_MISSING:${key}`, 41);
  }
}

const precert = evidence.fullPrecertificationRun ?? {};
if (precert.status !== "PASS")
  fail(`NO_GO_FULL_EDEN_FULL_PRECERTIFICATION_NOT_PASS:${precert.status}`, 19);
if (!evidence.sealedHeadSha || !evidence.sealedBaseSha)
  fail("NO_GO_FULL_EDEN_SEALED_SHA_MISSING", 20);
if (precert.headSha !== evidence.sealedHeadSha) {
  fail(
    `NO_GO_FULL_EDEN_PRECERTIFICATION_SHA_MISMATCH:run=${precert.headSha}:sealed=${evidence.sealedHeadSha}`,
    21,
  );
}
if (!precert.runId || !precert.artifactId || !precert.artifactDigest) {
  fail("NO_GO_FULL_EDEN_PRECERTIFICATION_EVIDENCE_INCOMPLETE", 22);
}

for (const gate of evidence.externalGateEvidence ?? []) {
  if (!gate?.id || !gate?.reason || gate.internalReadiness !== "PASS") {
    fail("NO_GO_FULL_EDEN_EXTERNAL_GATE_EVIDENCE_INVALID", 23);
  }
  if (
    ![
      "credential",
      "oauth",
      "phone_sip",
      "bank_money",
      "dns_deploy",
      "real_canary",
      "provider_go",
      "mfa_live",
      "real_restore",
      "explicit_product_security_decision",
    ].includes(gate.class)
  ) {
    fail(`NO_GO_FULL_EDEN_EXTERNAL_GATE_CLASS_INVALID:${gate.class}`, 24);
  }
}

if (!Array.isArray(evidence.sealedFiles) || evidence.sealedFiles.length === 0) {
  fail("NO_GO_FULL_EDEN_SEALED_FILES_EMPTY", 25);
}

const normalized = [];
for (const entry of evidence.sealedFiles) {
  if (!entry?.path || !entry?.sha256) fail("NO_GO_FULL_EDEN_SEAL_ENTRY_INVALID", 26);
  const absolute = path.join(ROOT, entry.path);
  if (!existsSync(absolute)) fail(`NO_GO_FULL_EDEN_SEALED_FILE_MISSING:${entry.path}`, 27);
  const actual = sha256(readFileSync(absolute));
  if (actual !== entry.sha256) fail(`NO_GO_FULL_EDEN_SEAL_HASH_MISMATCH:${entry.path}`, 28);
  normalized.push(`${entry.path}:${actual}`);
}
normalized.sort();
const aggregate = sha256(Buffer.from(normalized.join("\n") + "\n"));
if (evidence.sealSha256 !== aggregate) {
  fail(
    `NO_GO_FULL_EDEN_AGGREGATE_SEAL_MISMATCH:expected=${evidence.sealSha256}:actual=${aggregate}`,
    29,
  );
}

console.log("EVA_FULL_EDEN_UNDER10_SEAL_PASS");
console.log("SOL_REQUIRED:false");
console.log(`CLINIC_MANDATORY_PROOFS:${(clinic.mandatoryProofs ?? []).length}`);
console.log(`FINANCIAL_MANDATORY_PROOFS:${(financial.mandatoryProofs ?? []).length}`);
console.log(`FINANCE_MAXIMUM_MANDATORY_PROOFS:${(financeMaximum.requiredProofs ?? []).length}`);
console.log(
  `FINANCIAL_DIRECT_EXECUTION_HARD_CEILING_SECONDS:${financial.directExecutionHardCeilingSeconds}`,
);
console.log(`CANONICAL_OUTCOMES:${Object.keys(coverage.requiredOutcomes).length}`);
console.log(`BUSINESS_RULE_SUITES:${Object.keys(coverage.businessRuleSuites).length}`);
console.log(`HIGH_RISK_BUSINESS_RULES:${Object.keys(highRiskRules).length}`);
console.log(`FUNCTIONAL_WORKSPACES:${Object.keys(coverage.functionalWorkspaces).length}`);
console.log(`SEALED_FILES:${normalized.length}`);
console.log(`SEAL_SHA256:${aggregate}`);
console.log(`SEALED_BASE_SHA:${evidence.sealedBaseSha}`);
console.log(`SEALED_HEAD_SHA:${evidence.sealedHeadSha}`);
console.log(`FULL_PRECERTIFICATION_RUN:${precert.runId}`);
