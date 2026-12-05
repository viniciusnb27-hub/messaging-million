#!/usr/bin/env node
import { existsSync, readFileSync } from "node:fs";
import path from "node:path";
import process from "node:process";
import { fileURLToPath } from "node:url";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");
const SPEC = "docs/eden/specs/full-eden-under10/financial-intelligence.json";
const COVERAGE = "docs/eden/specs/full-eden-under10/coverage-matrix.json";
const LUNA_D = "docs/eden/specs/full-eden-under10/luna-d.json";
const TERRA = "docs/eden/specs/full-eden-under10/terra.json";
const PROOF = "docs/eden/evidence/full-eden-under10/FINANCIAL-INTELLIGENCE-PROOF.json";

function fail(message, code = 1) {
  console.error(message);
  process.exit(code);
}

function load(relative) {
  const file = path.join(ROOT, relative);
  if (!existsSync(file)) fail(`NO_GO_FINANCIAL_INTELLIGENCE_FILE_MISSING:${relative}`, 2);
  return JSON.parse(readFileSync(file, "utf8"));
}

function text(relative) {
  const file = path.join(ROOT, relative);
  if (!existsSync(file)) fail(`NO_GO_FINANCIAL_INTELLIGENCE_FILE_MISSING:${relative}`, 2);
  return readFileSync(file, "utf8");
}

const spec = load(SPEC);
const coverage = load(COVERAGE);
const lunaD = load(LUNA_D);
const terra = load(TERRA);
const proof = load(PROOF);

if (spec.status !== "MANDATORY_PREBUILD_CONTRACT")
  fail("NO_GO_FINANCIAL_INTELLIGENCE_SPEC_STATUS", 3);
if (spec.singleLedger !== "FINANCE_V11") fail("NO_GO_FINANCIAL_INTELLIGENCE_SECOND_LEDGER", 3);
if (spec.externalMoneyEffects !== false)
  fail("NO_GO_FINANCIAL_INTELLIGENCE_EXTERNAL_EFFECT_ENABLED", 3);
if (spec.directExecutionHardCeilingSeconds !== 300)
  fail("NO_GO_FINANCIAL_INTELLIGENCE_NOT_UNDER5", 3);
if (terra.financialIntelligenceDirectBudgetSeconds !== 300)
  fail("NO_GO_FINANCIAL_INTELLIGENCE_TERRA_BUDGET", 3);

for (const capability of [
  "ACTUALS",
  "PLAN",
  "FORECAST",
  "SIMULATE",
  "PROJECT_STATEMENTS",
  "ALLOCATE_CAPITAL",
  "HEALTH_BRIEF",
  "AGENT_CONTEXT",
]) {
  if (!spec.capabilities?.includes(capability)) {
    fail(`NO_GO_FINANCIAL_INTELLIGENCE_CAPABILITY_MISSING:${capability}`, 4);
  }
}

for (const outcome of [
  "FINANCIAL_INTELLIGENCE_PLANNING_SIMULATION_READY",
  "FINANCIAL_PROJECTED_STATEMENTS_READY",
  "FINANCIAL_CAPITAL_ALLOCATION_READY",
  "FINANCIAL_HEALTH_BRIEF_READY",
  "EVA_AGENT_FINANCIAL_CONTEXT_GOVERNED",
]) {
  if (coverage.requiredOutcomes?.[outcome] == null) {
    fail(`NO_GO_FINANCIAL_INTELLIGENCE_COVERAGE_MISSING:${outcome}`, 4);
  }
}

if (coverage.businessRuleSuites?.financial_intelligence_forecast_scenarios_unit_economics == null) {
  fail("NO_GO_FINANCIAL_INTELLIGENCE_RULE_SUITE_MISSING", 4);
}
if (!lunaD.completion?.includes("FINANCIAL_INTELLIGENCE_PLANNING_SIMULATION_READY")) {
  fail("NO_GO_FINANCIAL_INTELLIGENCE_LUNA_D_OWNERSHIP_MISSING", 4);
}
if (!Array.isArray(spec.mandatoryProofs) || spec.mandatoryProofs.length < 13) {
  fail("NO_GO_FINANCIAL_INTELLIGENCE_PROOF_CONTRACT_INCOMPLETE", 5);
}
for (const proofId of spec.mandatoryProofs) {
  if (!(proofId in (proof.observed ?? {}))) {
    fail(`NO_GO_FINANCIAL_INTELLIGENCE_PROOF_SLOT_MISSING:${proofId}`, 5);
  }
}
for (const relative of spec.implementationFiles ?? []) {
  if (!existsSync(path.join(ROOT, relative))) {
    fail(`NO_GO_FINANCIAL_INTELLIGENCE_IMPLEMENTATION_FILE_MISSING:${relative}`, 6);
  }
}

const migration = text("supabase/migrations/20260818190400_eva_financial_intelligence.sql");
const hardening = text(
  "supabase/migrations/20260818190500_eva_financial_intelligence_hardening.sql",
);
const context = text("supabase/migrations/20260818190600_eva_financial_context_snapshot.sql");
const advanced = text(
  "supabase/migrations/20260818190700_eva_financial_statements_capital_allocation.sql",
);
const statementsHardening = text(
  "supabase/migrations/20260818190800_eva_financial_statements_generation_hardening.sql",
);
const integratedStatements = text(
  "supabase/migrations/20260818190900_eva_financial_three_statement_integration.sql",
);
const health = text("supabase/migrations/20260818191000_eva_financial_health_brief.sql");
const healthContext = text("supabase/migrations/20260818191100_eva_financial_context_health.sql");
const capitalGuard = text(
  "supabase/migrations/20260818191200_eva_financial_capital_allocation_guard.sql",
);
const agentContext = text("supabase/migrations/20260818191300_eva_eden_agent_context_snapshot.sql");
const modules = text("src/lib/eva/v11/modules.ts");
const routes = text("src/lib/eva/v11/planned-routes.tsx");
const client = text("src/lib/eva/financial-intelligence.ts");
const advancedClient = text("src/lib/eva/financial-intelligence-advanced.ts");
const healthClient = text("src/lib/eva/financial-health.ts");
const operatingUi = text(
  "src/pages/v11/finance-workspace/FinancialIntelligenceOperatingSystemV11Page.tsx",
);
const statementsUi = text("src/components/eva/FinancialStatementsPanel.tsx");
const allocationUi = text("src/components/eva/FinancialCapitalAllocationPanel.tsx");
const healthUi = text("src/components/eva/FinancialHealthBriefPanel.tsx");
const dbTest = text("supabase/tests/database/eva_financial_intelligence.test.sql");
const advancedDbTest = text("supabase/tests/database/eva_financial_intelligence_advanced.test.sql");
const allocationGuardTest = text(
  "supabase/tests/database/eva_financial_capital_allocation_guard.test.sql",
);
const agentContextTest = text("supabase/tests/database/eva_eden_agent_financial_context.test.sql");

for (const required of [
  "eva_financial_models",
  "eva_financial_model_versions",
  "eva_financial_scenarios",
  "eva_financial_assumptions",
  "eva_financial_forecast_months",
  "eva_financial_decision_simulations",
  "eva_financial_intelligence_summary",
  "eva_financial_simulate",
  "private.eva_financial_project",
  "revoke insert, update, delete",
]) {
  if (!migration.includes(required))
    fail(`NO_GO_FINANCIAL_INTELLIGENCE_MIGRATION_CONTRACT:${required}`, 7);
}
if (!hardening.includes("Simulation missing approved/overridden critical drivers")) {
  fail("NO_GO_FINANCIAL_INTELLIGENCE_SIMULATION_FAIL_CLOSED_MISSING", 8);
}
if (
  !context.includes("eva_financial_context_snapshot") ||
  !context.includes("externalEffects',false")
) {
  fail("NO_GO_FINANCIAL_INTELLIGENCE_EDEN_CONTEXT_MISSING", 8);
}

for (const required of [
  "eva_financial_statement_snapshots",
  "eva_financial_capital_allocation_runs",
  "eva_financial_missing_accounting_drivers",
]) {
  if (!advanced.includes(required))
    fail(`NO_GO_FINANCIAL_ADVANCED_MIGRATION_MISSING:${required}`, 8);
}
if (!statementsHardening.includes("eva_financial_generate_projected_statements")) {
  fail("NO_GO_FINANCIAL_PROJECTED_STATEMENTS_RPC_MISSING", 8);
}
for (const required of [
  "operatingCashFlowCents",
  "investingCashFlowCents",
  "financingCashFlowCents",
  "balanceCheckCents",
  "OPENING_BALANCE_NOT_TIED",
  "BALANCE_OUT_OF_TOLERANCE",
]) {
  if (!integratedStatements.includes(required)) {
    fail(`NO_GO_FINANCIAL_THREE_STATEMENT_INTEGRATION_MISSING:${required}`, 8);
  }
}
for (const required of [
  "eva_financial_health_brief",
  "ASSISTIVE_ONLY",
  "humanApprovalRequiredForSensitiveAction",
]) {
  if (!health.includes(required)) fail(`NO_GO_FINANCIAL_HEALTH_MISSING:${required}`, 8);
}
if (!healthContext.includes("'health',coalesce(v_health,'{}'::jsonb)")) {
  fail("NO_GO_FINANCIAL_HEALTH_CONTEXT_MISSING", 8);
}
for (const required of [
  "Capital allocation requires an explicit operational-effect override",
  "v_allowed",
  "Capital allocation override not allowed",
]) {
  if (!capitalGuard.includes(required))
    fail(`NO_GO_FINANCIAL_CAPITAL_GUARD_MISSING:${required}`, 8);
}
if (capitalGuard.includes("'starting_cash_cents'")) {
  fail("NO_GO_FINANCIAL_CAPITAL_GUARD_STARTING_CASH_ALLOWLISTED", 8);
}
if (
  !allocationGuardTest.includes("starting_cash_cents") ||
  !allocationGuardTest.includes("starting cash cannot be manipulated")
) {
  fail("NO_GO_FINANCIAL_CAPITAL_GUARD_STARTING_CASH_TEST_MISSING", 8);
}
if (
  !agentContext.includes("eva_eden_agent_context_snapshot") ||
  !agentContext.includes("NOT_AUTHORIZED")
) {
  fail("NO_GO_FINANCIAL_AGENT_CONTEXT_GATING_MISSING", 8);
}

if (
  !modules.includes('key: "finance.planning"') ||
  !routes.includes("FinancialIntelligenceOperatingSystemV11Page")
) {
  fail("NO_GO_FINANCIAL_INTELLIGENCE_ROUTE_NOT_MATERIALIZED", 9);
}
if (
  !client.includes("fetchFinancialContextSnapshot") ||
  !client.includes("FINANCIAL_SCOPE_OPTIONS")
) {
  fail("NO_GO_FINANCIAL_INTELLIGENCE_CLIENT_CONTEXT_MISSING", 9);
}
if (!advancedClient.includes("useFinancialAdvancedActions"))
  fail("NO_GO_FINANCIAL_ADVANCED_CLIENT_MISSING", 9);
if (!healthClient.includes("useFinancialHealthBrief"))
  fail("NO_GO_FINANCIAL_HEALTH_CLIENT_MISSING", 9);
for (const required of [
  "FinancialHealthBriefPanel",
  "FinancialStatementsPanel",
  "FinancialCapitalAllocationPanel",
]) {
  if (!operatingUi.includes(required)) fail(`NO_GO_FINANCIAL_OPERATING_UI_MISSING:${required}`, 9);
}
if (
  !statementsUi.includes("Demonstrativos projetados") ||
  !statementsUi.includes("Controle de fechamento")
) {
  fail("NO_GO_FINANCIAL_STATEMENTS_UI_MISSING", 9);
}
if (!allocationUi.includes("Alocação de capital") || !allocationUi.includes("DRY_RUN")) {
  fail("NO_GO_FINANCIAL_CAPITAL_ALLOCATION_UI_MISSING", 9);
}
if (!healthUi.includes("Brief financeiro da EVA") || !healthUi.includes("Sinais explicáveis")) {
  fail("NO_GO_FINANCIAL_HEALTH_UI_MISSING", 9);
}

if (!dbTest.includes("break-even units") || !dbTest.includes("external money effects")) {
  fail("NO_GO_FINANCIAL_INTELLIGENCE_DETERMINISTIC_TEST_MISSING", 10);
}
for (const [name, content, needle] of [
  ["advanced", advancedDbTest, "projected statements"],
  ["allocationGuard", allocationGuardTest, "starting_cash_cents"],
  [
    "agentContext",
    agentContextTest,
    "financial context has an explicit unauthorized redaction state",
  ],
]) {
  if (!content.includes(needle))
    fail(`NO_GO_FINANCIAL_ADVANCED_TEST_MISSING:${name}:${needle}`, 10);
}

const forbiddenPatterns = [
  /create\s+table[^;]*(?:second_ledger|parallel_ledger)/i,
  /provider.*(?:pix|payout).*enabled\s*=\s*true/i,
  /externalMoneyEffects["']?\s*[:=]\s*true/i,
  /humanApprovalRequiredForCapitalAllocation["']?\s*[:=]\s*false/i,
];
for (const [name, content] of Object.entries({
  migration,
  hardening,
  context,
  advanced,
  integratedStatements,
  health,
  capitalGuard,
  agentContext,
  client,
  advancedClient,
  healthClient,
  operatingUi,
})) {
  for (const pattern of forbiddenPatterns) {
    if (pattern.test(content))
      fail(`NO_GO_FINANCIAL_INTELLIGENCE_FORBIDDEN_PATTERN:${name}:${pattern}`, 11);
  }
}

console.log("EVA_FINANCIAL_INTELLIGENCE_CONTRACT_PASS");
console.log("SINGLE_LEDGER:FINANCE_V11");
console.log("PROJECTED_STATEMENTS:INTEGRATED_FAIL_CLOSED");
console.log("CAPITAL_ALLOCATION:DRY_RUN_GUARDED");
console.log("FINANCIAL_HEALTH:APPROVED_GUARDRAILS_ONLY");
console.log("AGENT_FINANCIAL_CONTEXT:CAPABILITY_GATED_OR_REDACTED");
console.log("FINANCIAL_DIRECT_EXECUTION_HARD_CEILING_SECONDS:300");
console.log(`MANDATORY_PROOFS:${spec.mandatoryProofs.length}`);
console.log("EXTERNAL_MONEY_EFFECTS:false");
