#!/usr/bin/env node
import { existsSync, readFileSync } from "node:fs";

const required = [
  "src/lib/orchestrator/engine.ts",
  "src/lib/orchestrator/router.ts",
  "src/lib/orchestrator/policy-engine.ts",
  "src/lib/orchestrator/shadow-hook.ts",
  "src/lib/orchestrator/m1-shadow-bridge.ts",
  "src/lib/orchestrator/trace.ts",
  "src/lib/orchestrator/sales-autonomy.ts",
  "src/lib/orchestrator/sales-orchestrator.ts",
  "src/config/orchestrator/sales-prompts.ts",
  "supabase/functions/_shared/sales-orchestrator-shadow.ts",
  "supabase/functions/process-message-worker/index.ts",
  "supabase/migrations/20260818073000_eva_orchestrator_sales_shadow.sql",
  "supabase/tests/database/eva_orchestrator_sales_shadow.test.sql",
  "tests/unit/sales-autonomy-under10.test.ts",
  "tests/unit/sales-orchestrator-under10.test.ts",
];
const promptSources = [
  "docs/eden/prebuild/sales-autonomy/constitution.md",
  "docs/eden/prebuild/sales-autonomy/prompts/orchestrator.md",
  "docs/eden/prebuild/sales-autonomy/prompts/outbound-acquisition.md",
  "docs/eden/prebuild/sales-autonomy/prompts/sales-b2c.md",
  "docs/eden/prebuild/sales-autonomy/prompts/sales-b2b.md",
  "docs/eden/prebuild/sales-autonomy/prompts/access-scheduling.md",
  "docs/eden/prebuild/sales-autonomy/prompts/compliance-handoff.md",
  "docs/eden/prebuild/sales-autonomy/prompts/sales-auditor-shadow.md",
];

const missing = [...required, ...promptSources].filter((path) => !existsSync(path));
if (missing.length) {
  console.error(`NO_GO_ORCHESTRATOR_CAPSULE_NOT_MATERIALIZED:${missing.join(",")}`);
  process.exit(2);
}

const autonomy = readFileSync("src/lib/orchestrator/sales-autonomy.ts", "utf8");
const sales = readFileSync("src/lib/orchestrator/sales-orchestrator.ts", "utf8");
const shadow = readFileSync("supabase/functions/_shared/sales-orchestrator-shadow.ts", "utf8");
const worker = readFileSync("supabase/functions/process-message-worker/index.ts", "utf8");
const migration = readFileSync(
  "supabase/migrations/20260818073000_eva_orchestrator_sales_shadow.sql",
  "utf8",
);
const promptRegistry = readFileSync("src/config/orchestrator/sales-prompts.ts", "utf8");

const canonicalAgents = [
  "eva_orchestrator",
  "eva_outbound_acquisition",
  "eva_sales_b2c",
  "eva_sales_b2b",
  "eva_access_scheduling",
  "eva_compliance_handoff",
  "eva_sales_auditor_shadow",
  "legacy_sales_monolith_v1",
];
for (const agent of canonicalAgents) {
  if (!autonomy.includes(`\"${agent}\"`))
    throw new Error(`NO_GO_ORCHESTRATOR_CANONICAL_AGENT_MISSING:${agent}`);
}
for (const agent of canonicalAgents.filter((id) => id !== "legacy_sales_monolith_v1")) {
  if (!promptRegistry.includes(agent))
    throw new Error(`NO_GO_ORCHESTRATOR_PROMPT_SOURCE_MISSING:${agent}`);
}
if (!sales.includes("shouldAffectLegacyFlow: false"))
  throw new Error("NO_GO_ORCHESTRATOR_LEGACY_EFFECT_CONTRACT_MISSING");
if (!sales.includes('auditorAgent: "eva_sales_auditor_shadow"'))
  throw new Error("NO_GO_ORCHESTRATOR_AUDITOR_CONTRACT_MISSING");
if (
  !shadow.includes("shouldAffectLegacyFlow: false") ||
  !shadow.includes("auditorCustomerEffect: false")
)
  throw new Error("NO_GO_ORCHESTRATOR_EDGE_SHADOW_EFFECT_CONTRACT_MISSING");
if (
  !worker.includes("evaluateSalesOrchestratorShadow") ||
  !worker.includes("should_affect_legacy_flow: false")
)
  throw new Error("NO_GO_ORCHESTRATOR_WORKER_SHADOW_WIRING_MISSING");
if (!worker.includes('Deno.env.get("EVA_SALES_AUTONOMY_MODE") ?? "off"'))
  throw new Error("NO_GO_ORCHESTRATOR_DEFAULT_OFF_MISSING");
if (
  !migration.includes(
    "revoke all on public.eva_orchestrator_shadow_traces from anon, authenticated",
  )
)
  throw new Error("NO_GO_ORCHESTRATOR_RAW_TRACE_BROWSER_BOUNDARY_MISSING");
if (migration.includes("grant select on public.eva_orchestrator_shadow_traces to authenticated"))
  throw new Error("NO_GO_ORCHESTRATOR_RAW_TRACE_BROWSER_READ_ENABLED");

console.log(`ORCHESTRATOR_MATERIALIZED_FILES:${required.length}`);
console.log(`ORCHESTRATOR_CANONICAL_AGENTS:${canonicalAgents.length}`);
console.log(`ORCHESTRATOR_PROMPT_SOURCES:${promptSources.length}`);
console.log("ORCHESTRATOR_LEGACY_FLOW_SOVEREIGN:true");
console.log("ORCHESTRATOR_DEFAULT_MODE:off");
console.log("ORCHESTRATOR_RAW_TRACE_BROWSER_READ:false");
console.log("ORCHESTRATOR_EXTERNAL_EFFECTS:false");
console.log("RESULT:EVA_ORCHESTRATOR_MATERIALIZATION_PASS_PENDING_EXECUTED_TESTS_AND_SEAL");
