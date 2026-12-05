#!/usr/bin/env node
import { readFileSync } from "node:fs";
import path from "node:path";
import process from "node:process";
import { fileURLToPath } from "node:url";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");
const CONTRACT_PATH = path.join(ROOT, "docs/eden/specs/full-eden-under10/clinic-native.json");
const contract = JSON.parse(readFileSync(CONTRACT_PATH, "utf8"));

const fail = (message) => {
  console.error(`NO_GO_CLINIC_NATIVE_CONTRACT:${message}`);
  process.exit(1);
};

if (contract.status !== "MANDATORY_PREBUILD_CONTRACT") fail("status");
if (contract.identity?.canonicalEntity !== "CLIENT") fail("canonical_client_identity");
if (contract.identity?.patientIdentityAuthorityForbidden !== true)
  fail("patient_identity_authority");
if (contract.identity?.dependentMayExistWithoutOwnLogin !== true) fail("dependent_login_model");
if (contract.product?.clinicIsEvaProduct !== true) fail("clinic_product_authority");
if (contract.product?.agentOwnsClinic !== false) fail("agent_ownership");
if (contract.provider?.frontendDirectProviderCall !== false) fail("frontend_provider_call");
if (contract.provider?.frontendProviderSecret !== false) fail("frontend_provider_secret");
if (contract.appointments?.reuseExistingReadModel !== true) fail("appointments_reuse");
if (contract.appointments?.idempotencyRequired !== true) fail("appointment_idempotency");
if (contract.appointments?.reconciliationRequired !== true) fail("appointment_reconciliation");
if (contract.privacySecurity?.crossClientDeny !== true) fail("cross_client_negative");
if (contract.privacySecurity?.clinicalDataCommercialScoring !== false)
  fail("clinical_scoring_separation");
if (contract.execution?.reuseBeforeCreate !== true) fail("reuse_first");
if (contract.execution?.separateFinalExecutionPhase !== false) fail("separate_execution_phase");
if (contract.execution?.clinicDeltaDirectBudgetSeconds > 240) fail("clinic_budget_over_240s");
if (contract.execution?.solRequiredForPass !== false) fail("sol_mandatory");

const sol = String(contract.lanes?.SOL ?? "");
if (!sol.includes("DENY_BY_DEFAULT")) fail("sol_default_policy");

const requiredProofs = new Set(contract.mandatoryProofs ?? []);
for (const proof of [
  "client_not_patient_identity",
  "payer_dependent_relationship",
  "authorized_beneficiary_switch",
  "clinic_product_authority",
  "provider_boundary_no_browser_secret",
  "appointments_idempotent_reconciled",
  "cross_client_negative",
  "clinical_commercial_separation",
  "sol_not_required",
]) {
  if (!requiredProofs.has(proof)) fail(`missing_proof:${proof}`);
}

console.log("EVA_CLINIC_NATIVE_CONTRACT_PASS");
console.log(`MANDATORY_PROOFS:${requiredProofs.size}`);
console.log(`CLINIC_DELTA_BUDGET_SECONDS:${contract.execution.clinicDeltaDirectBudgetSeconds}`);
console.log("SOL_REQUIRED:false");
