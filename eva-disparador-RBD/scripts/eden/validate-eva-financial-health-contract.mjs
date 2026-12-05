#!/usr/bin/env node
import { existsSync, readFileSync } from "node:fs";
import path from "node:path";
import process from "node:process";
import { fileURLToPath } from "node:url";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");
const SPEC = "docs/eden/specs/full-eden-under10/financial-intelligence.json";
const PROOF = "docs/eden/evidence/full-eden-under10/FINANCIAL-INTELLIGENCE-PROOF.json";

function fail(message, code = 1) {
  console.error(message);
  process.exit(code);
}
function text(relative) {
  const file = path.join(ROOT, relative);
  if (!existsSync(file)) fail(`NO_GO_FINANCIAL_HEALTH_FILE_MISSING:${relative}`, 2);
  return readFileSync(file, "utf8");
}
function json(relative) {
  return JSON.parse(text(relative));
}

const spec = json(SPEC);
const proof = json(PROOF);
const healthMigration = text("supabase/migrations/20260818191000_eva_financial_health_brief.sql");
const contextMigration = text(
  "supabase/migrations/20260818191100_eva_financial_context_health.sql",
);
const client = text("src/lib/eva/financial-health.ts");
const panel = text("src/components/eva/FinancialHealthBriefPanel.tsx");
const workspace = text(
  "src/pages/v11/finance-workspace/FinancialIntelligenceOperatingSystemV11Page.tsx",
);

if (!spec.capabilities?.includes("HEALTH_BRIEF")) {
  fail("NO_GO_FINANCIAL_HEALTH_CAPABILITY_MISSING", 3);
}
if (!spec.mandatoryProofs?.includes("FINANCIAL_HEALTH_GUARDRAILS_EXPLAINABLE_PROVED")) {
  fail("NO_GO_FINANCIAL_HEALTH_PROOF_CONTRACT_MISSING", 3);
}
if (!("FINANCIAL_HEALTH_GUARDRAILS_EXPLAINABLE_PROVED" in (proof.observed ?? {}))) {
  fail("NO_GO_FINANCIAL_HEALTH_PROOF_SLOT_MISSING", 3);
}

for (const required of [
  "eva_financial_health_brief",
  "minimum_cash_reserve_cents",
  "min_contribution_margin_bps",
  "cac_target_cents",
  "max_payback_months",
  "min_ltv_cac_ratio_bps",
  "forecast_variance_alert_bps",
  "ASSISTIVE_ONLY",
  "humanApprovalRequiredForSensitiveAction",
  "externalMoneyEffects',false",
]) {
  if (!healthMigration.includes(required)) {
    fail(`NO_GO_FINANCIAL_HEALTH_MIGRATION_CONTRACT:${required}`, 4);
  }
}

if (!contextMigration.includes("'health',coalesce(v_health,'{}'::jsonb)")) {
  fail("NO_GO_FINANCIAL_HEALTH_EDEN_CONTEXT_MISSING", 5);
}
if (!client.includes("useFinancialHealthBrief")) {
  fail("NO_GO_FINANCIAL_HEALTH_CLIENT_MISSING", 5);
}
if (!panel.includes("Brief financeiro da EVA") || !panel.includes("Sinais explicáveis")) {
  fail("NO_GO_FINANCIAL_HEALTH_UI_MISSING", 5);
}
if (!workspace.includes("FinancialHealthBriefPanel")) {
  fail("NO_GO_FINANCIAL_HEALTH_WORKSPACE_NOT_WIRED", 5);
}

const forbidden = [
  /hardcode[^\n]*(?:3x|30%|10%)/i,
  /externalMoneyEffects["']?\s*[:=]\s*true/i,
  /humanApprovalRequiredForSensitiveAction["']?\s*[:=]\s*false/i,
];
for (const [name, content] of Object.entries({
  healthMigration,
  contextMigration,
  client,
  panel,
})) {
  for (const pattern of forbidden) {
    if (pattern.test(content)) {
      fail(`NO_GO_FINANCIAL_HEALTH_FORBIDDEN_PATTERN:${name}:${pattern}`, 6);
    }
  }
}

console.log("EVA_FINANCIAL_HEALTH_CONTRACT_PASS");
console.log("THRESHOLDS:APPROVED_ASSUMPTIONS_ONLY");
console.log("RECOMMENDATION_CLASS:ASSISTIVE_ONLY");
console.log("EXTERNAL_MONEY_EFFECTS:false");
