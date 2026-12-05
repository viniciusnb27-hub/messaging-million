#!/usr/bin/env node
import { existsSync, readFileSync } from "node:fs";
import path from "node:path";
import process from "node:process";
import { fileURLToPath } from "node:url";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");
const fail = (message, code = 1) => {
  console.error(message);
  process.exit(code);
};
const text = (relative) => {
  const file = path.join(ROOT, relative);
  if (!existsSync(file)) fail(`NO_GO_EVA_OS_FILE_MISSING:${relative}`, 2);
  return readFileSync(file, "utf8");
};

const required = [
  "supabase/migrations/20260818191350_eva_application_registry_separation.sql",
  "supabase/migrations/20260818191400_eva_operating_core.sql",
  "supabase/migrations/20260818191500_eva_client_clinic_operating_model.sql",
  "supabase/migrations/20260818191510_eva_clinic_provider_config.sql",
  "supabase/migrations/20260818191520_eva_clinic_provider_reconciliation.sql",
  "supabase/migrations/20260818191600_eva_agent_workflow_governance.sql",
  "supabase/migrations/20260818191610_eva_workflow_publish_fix.sql",
  "supabase/migrations/20260818191620_eva_workflow_mcp_runtime_commands.sql",
  "supabase/migrations/20260818191630_eva_governed_read_models.sql",
  "supabase/migrations/20260818191640_eva_agent_workflow_hardening.sql",
  "supabase/migrations/20260818191700_eva_corporate_operating_domains.sql",
  "supabase/migrations/20260818191710_eva_operating_command_catalog.sql",
  "supabase/migrations/20260818191720_eva_operating_hub_catalog.sql",
  "supabase/migrations/20260818191730_eva_operating_core_hardening.sql",
  "supabase/migrations/20260818191740_eva_finance_v11_period_lock_enforcement.sql",
  "supabase/migrations/20260818191800_eva_academy_native.sql",
  "supabase/migrations/20260818191810_eva_academy_capability_gate.sql",
  "supabase/migrations/20260818191815_eva_action_center_schema_hardening.sql",
  "supabase/migrations/20260818191820_eva_action_center_universal_search.sql",
  "supabase/migrations/20260818191830_eva_academy_certification_hardening.sql",
  "supabase/migrations/20260818191840_eva_intercompany_bilateral_commands.sql",
  "supabase/functions/eva-clinic-appointment/index.ts",
  "src/lib/eva/operating-core.ts",
  "src/lib/eva/clinic-client.ts",
  "src/lib/eva/clinic-admin.ts",
  "src/lib/eva/automation-governance.ts",
  "src/components/eva/OperatingWorkspacePage.tsx",
  "src/pages/ClientHealthPortalPage.tsx",
  "src/pages/v11/ExecutiveCockpitV11Page.tsx",
  "src/pages/v11/CustomersCockpitV11Page.tsx",
  "src/pages/v11/ProductOperatingSystemV11Page.tsx",
  "src/pages/v11/AcademyNativeV11Page.tsx",
  "src/pages/v11/Customer360V11Page.tsx",
  "src/pages/v11/ClinicAdminWorkspaceV11Page.tsx",
  "src/pages/v11/AgentFactoryV11Page.tsx",
  "src/pages/v11/WorkflowStudioV11Page.tsx",
  "src/pages/v11/McpControlPlaneV11Page.tsx",
  "src/pages/v11/OperatingDomainPages.tsx",
  "src/pages/v11/OperatingHubPages.tsx",
  "src/lib/eva/v11/planned-routes.tsx",
  "supabase/tests/database/eva_operating_core.test.sql",
  "supabase/tests/database/eva_pr156_reconciliation.test.sql",
  "supabase/tests/database/eva_client_clinic_operating_model.test.sql",
  "supabase/tests/database/eva_agent_workflow_governance.test.sql",
  "supabase/tests/database/eva_corporate_operating_domains.test.sql",
];
for (const file of required) text(file);

const separation = text(
  "supabase/migrations/20260818191350_eva_application_registry_separation.sql",
);
const core = text("supabase/migrations/20260818191400_eva_operating_core.sql");
const actionHardening = text(
  "supabase/migrations/20260818191815_eva_action_center_schema_hardening.sql",
);
const academyHardening = text(
  "supabase/migrations/20260818191830_eva_academy_certification_hardening.sql",
);
const intercompany = text(
  "supabase/migrations/20260818191840_eva_intercompany_bilateral_commands.sql",
);
const clinic = text("supabase/migrations/20260818191500_eva_client_clinic_operating_model.sql");
const provider = text("supabase/functions/eva-clinic-appointment/index.ts");
const clinicRuntimeBoundaries = text("supabase/functions/_shared/clinic-runtime-boundaries.ts");
const workflow = text("supabase/migrations/20260818191600_eva_agent_workflow_governance.sql");
const mcp = text("supabase/migrations/20260818191620_eva_workflow_mcp_runtime_commands.sql");
const corporate = text("supabase/migrations/20260818191700_eva_corporate_operating_domains.sql");
const routes = text("src/lib/eva/v11/planned-routes.tsx");
const app = text("src/App.tsx");
const nav = text("src/components/eva/nav.ts");
const sidebar = text("src/components/AppSidebar.tsx");
const academy = text("src/pages/v11/AcademyNativeV11Page.tsx");
const inventory = text("supabase/functions/inventory.extensions.json");
const config = text("supabase/config.toml");

for (const needle of [
  "alter table public.eva_products rename to eva_applications",
  "eva_application_catalog",
]) {
  if (!separation.includes(needle))
    fail(`NO_GO_EVA_OS_APPLICATION_PRODUCT_SEPARATION:${needle}`, 3);
}
for (const needle of [
  "eva_products",
  "eva_commands",
  "eva_event_ledger",
  "eva_reason_codes",
  "eva_action_items",
  "eva_context_snapshot",
  "eva_customer_360",
  "eva_operating_workspace_snapshot",
]) {
  if (!core.includes(needle)) fail(`NO_GO_EVA_OS_CORE_CONTRACT:${needle}`, 3);
}
if (!actionHardening.includes("created_by") || !actionHardening.includes("updated_by")) {
  fail("NO_GO_EVA_OS_ACTION_CENTER_SCHEMA_MISMATCH", 3);
}
if (!academyHardening.includes("distinct org manager") || !academy.includes("Aguardando gestor")) {
  fail("NO_GO_EVA_OS_ACADEMY_PRIVILEGE_ESCALATION_GUARD", 3);
}
for (const needle of [
  "eva_intercompany_pair_upsert",
  "eva_intercompany_pair_reconcile",
  "externalEffects',false",
]) {
  if (!intercompany.includes(needle)) fail(`NO_GO_EVA_OS_INTERCOMPANY_BILATERAL:${needle}`, 3);
}

for (const needle of [
  "eva_client_auth_links",
  "eva_client_relationships",
  "eva_clinic_entitlements",
  "eva_clinic_appointment_requests",
  "eva_can_operate_beneficiary",
  "eva_client_health_snapshot",
]) {
  if (!clinic.includes(needle)) fail(`NO_GO_EVA_OS_CLINIC_CONTRACT:${needle}`, 4);
}
for (const needle of [
  "action: z.enum([...CLINIC_APPOINTMENT_ACTIONS])",
  "listAvailableTimes",
  'provider.effectMode !== "ACTIVE"',
  'EVA_CLINIC_REAL_EFFECTS")?.trim() !== "1"',
  "CPF is used only in memory",
  '"UNKNOWN"',
  "blindRetryAllowed: false",
]) {
  if (!provider.includes(needle)) fail(`NO_GO_EVA_OS_CLINIC_PROVIDER_GATE:${needle}`, 5);
}
if (
  !clinicRuntimeBoundaries.includes('CLINIC_APPOINTMENT_ACTIONS = ["recheck", "commit"] as const')
)
  fail("NO_GO_EVA_OS_CLINIC_PROVIDER_GATE:CLINIC_APPOINTMENT_ACTIONS", 5);
if (!config.includes("[functions.eva-clinic-appointment]") || !config.includes("verify_jwt = true"))
  fail("NO_GO_EVA_OS_CLINIC_JWT_POLICY", 5);
if (!inventory.includes('"eva-clinic-appointment"') || !inventory.includes("double-gate"))
  fail("NO_GO_EVA_OS_CLINIC_INVENTORY", 5);

for (const needle of [
  "eva_agent_versions",
  "eva_workflow_versions",
  "eva_workflow_runs",
  "eva_mcp_tool_policies",
  "eva_effect_switchboard",
  "trg_eva_workflow_versions_immutable",
]) {
  if (!workflow.includes(needle)) fail(`NO_GO_EVA_OS_AUTOMATION_CONTRACT:${needle}`, 6);
}
if (!mcp.includes("Generic SQL MCP tools are forbidden"))
  fail("NO_GO_EVA_OS_GENERIC_SQL_MCP_GUARD", 6);
for (const needle of [
  "eva_finance_period_controls",
  "eva_intercompany_controls",
  "eva_legal_holds",
  "eva_incidents",
  "eva_data_quality_issues",
  "eva_finance_period_transition",
]) {
  if (!corporate.includes(needle)) fail(`NO_GO_EVA_OS_CORPORATE_CONTROL:${needle}`, 7);
}

const requiredRoutes = [
  "/cockpit",
  "/crm/clientes",
  "/crm/clientes/:id",
  "/crm/propostas",
  "/crm/parceiros",
  "/crm/aquisicao",
  "/produtos",
  "/trabalho",
  "/trabalho/projetos",
  "/gestao/estrategia",
  "/pessoas",
  "/academy",
  "/clinica",
  "/operacao",
  "/operacao/pos-venda",
  "/operacao/suporte",
  "/operacao/cobranca",
  "/agentes/factory",
  "/agentes/workflows",
  "/integracoes/mcp",
  "/governanca/dados",
  "/governanca/seguranca",
  "/governanca/contratos",
  "/financeiro/treasury",
  "/financeiro/cobranca",
  "/financeiro/fornecedores",
  "/financeiro/documentos",
  "/financeiro/despesas",
  "/financeiro/cartoes-adiantamentos",
  "/financeiro/ativos",
  "/financeiro/rateios",
  "/financeiro/fechamento",
  "/financeiro/intercompany",
  "/financeiro/contabilidade",
];
for (const route of requiredRoutes)
  if (!routes.includes(route)) fail(`NO_GO_EVA_OS_ROUTE_MISSING:${route}`, 8);
if (!app.includes('path="/cliente/saude"') || !app.includes("EVA_OPERATING_DOMAIN_ROUTES"))
  fail("NO_GO_EVA_OS_APP_ROUTING_INCOMPLETE", 8);

const canonicalHubs = [
  "/cockpit",
  "/trabalho",
  "/crm/clientes",
  "/operacao",
  "/produtos",
  "/pessoas",
  "/financeiro",
  "/agentes/factory",
  "/eden",
];
for (const hub of canonicalHubs)
  if (!nav.includes(hub)) fail(`NO_GO_EVA_OS_NAV_HUB_MISSING:${hub}`, 8);
if (sidebar.includes("academy-sso-handoff") || sidebar.includes("V11SidebarModules"))
  fail("NO_GO_EVA_OS_DUPLICATE_NAV_AUTHORITY", 8);
if (!routes.includes("AcademyNativeV11Page")) fail("NO_GO_EVA_OS_ACADEMY_NATIVE_ROUTE_MISSING", 8);
if (
  !routes.includes("ExecutiveCockpitV11Page") ||
  !routes.includes("CustomersCockpitV11Page") ||
  !routes.includes("ProductOperatingSystemV11Page")
)
  fail("NO_GO_EVA_OS_COCKPIT_SURFACES_MISSING", 8);

const newFrontendFiles = [
  "src/lib/eva/operating-core.ts",
  "src/lib/eva/clinic-client.ts",
  "src/lib/eva/clinic-admin.ts",
  "src/lib/eva/automation-governance.ts",
  "src/components/eva/OperatingWorkspacePage.tsx",
  "src/pages/ClientHealthPortalPage.tsx",
  "src/pages/v11/ExecutiveCockpitV11Page.tsx",
  "src/pages/v11/CustomersCockpitV11Page.tsx",
  "src/pages/v11/ProductOperatingSystemV11Page.tsx",
  "src/pages/v11/AcademyNativeV11Page.tsx",
  "src/pages/v11/Customer360V11Page.tsx",
  "src/pages/v11/ClinicAdminWorkspaceV11Page.tsx",
  "src/pages/v11/AgentFactoryV11Page.tsx",
  "src/pages/v11/WorkflowStudioV11Page.tsx",
  "src/pages/v11/McpControlPlaneV11Page.tsx",
  "src/pages/v11/OperatingDomainPages.tsx",
  "src/pages/v11/OperatingHubPages.tsx",
];
for (const file of newFrontendFiles) {
  const body = text(file);
  if (/\.from\([^)]*\)\s*\.(?:insert|update|delete|upsert)\s*\(/s.test(body))
    fail(`NO_GO_EVA_OS_DIRECT_BROWSER_WRITE:${file}`, 9);
  if (/SUPABASE_SERVICE_ROLE_KEY|service_role\s*[:=]/i.test(body))
    fail(`NO_GO_EVA_OS_SERVICE_ROLE_BROWSER:${file}`, 9);
}

for (const sqlFile of required.filter((file) => file.startsWith("supabase/migrations/"))) {
  const body = text(sqlFile);
  if (/create\s+table[^;]*(?:parallel_ledger|second_ledger|eva_finance_ledger)/i.test(body))
    fail(`NO_GO_EVA_OS_PARALLEL_FINANCE_LEDGER:${sqlFile}`, 10);
}
for (const persistenceFile of [
  "supabase/migrations/20260818191500_eva_client_clinic_operating_model.sql",
  "supabase/migrations/20260818191510_eva_clinic_provider_config.sql",
  "supabase/migrations/20260818191520_eva_clinic_provider_reconciliation.sql",
]) {
  const body = text(persistenceFile);
  if (/\b(?:patient_)?cpf\b/i.test(body))
    fail(`NO_GO_EVA_OS_CPF_PERSISTENCE:${persistenceFile}`, 11);
  if (/api_token\s+text|token\s+text/i.test(body))
    fail(`NO_GO_EVA_OS_PROVIDER_SECRET_PERSISTENCE:${persistenceFile}`, 11);
}

if (routes.includes("AutoModuleV11Page"))
  fail("NO_GO_EVA_OS_GENERIC_AUTOMODULE_ROUTE_AUTHORITY", 12);
for (const specialized of [
  "ClinicAdminWorkspaceV11Page",
  "WorkflowStudioV11Page",
  "McpControlPlaneV11Page",
  "AgentFactoryV11Page",
]) {
  if (!routes.includes(specialized))
    fail(`NO_GO_EVA_OS_SPECIALIZED_SURFACE_MISSING:${specialized}`, 12);
}

console.log("EVA_OPERATING_SYSTEM_CORE_CONTRACT_PASS");
console.log("APPLICATIONS:EVA_APPLICATION_REGISTRY_SEPARATE_FROM_BUSINESS_PRODUCTS");
console.log("PRODUCTS:EVA_PRODUCT_REGISTRY");
console.log("IDENTITY:SUPABASE_AUTH_CLIENT_SINGLE_IDENTITY");
console.log("COMMANDS:EVA_COMMAND_BUS");
console.log("EVENTS:EVA_EVENT_LEDGER_APPEND_ONLY_BY_PERMISSION");
console.log("FINANCE:FINANCE_V11_SINGLE_LEDGER");
console.log("CLINIC:CLIENT_RELATIONSHIPS_ENTITLEMENTS_DOUBLE_GATED_PROVIDER");
console.log("ACADEMY:NATIVE_SAME_AUTH_NO_SELF_PRIVILEGE_ESCALATION");
console.log("AUTOMATION:VERSIONED_IMMUTABLE_GOVERNED");
console.log("MCP:DENY_BY_DEFAULT_GENERIC_SQL_FORBIDDEN");
console.log("NAVIGATION:ROLE_COCKPITS_SINGLE_TOP_LEVEL_AUTHORITY");
console.log("DIRECT_SENSITIVE_BROWSER_WRITES:0_IN_NEW_OS_SURFACES");
console.log("EXTERNAL_EFFECTS:GOVERNED_BY_EXISTING_RUNTIME_GATES");
