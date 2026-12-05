import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const migration = readFileSync(
  "supabase/migrations/20261015060500_crm_global_filters_and_franchise_scope.sql",
  "utf8",
);
const inboundLead = readFileSync("supabase/functions/crm-inbound-lead/index.ts", "utf8");
const inboundQueueMigration = readFileSync(
  "supabase/migrations/20260720193000_crm_inbound_lead_queues.sql",
  "utf8",
);
const capabilitiesMigration = readFileSync(
  "supabase/migrations/20260901220000_seller_supervisor_forward_scope_and_conversation_control.sql",
  "utf8",
);
const capabilityTemplatesMigration = readFileSync(
  "supabase/migrations/20260808155751_eva_v11_access_org_units.sql",
  "utf8",
);
const unitScopeMigration = readFileSync(
  "supabase/migrations/20260817144041_eva_franchise_assigned_scope.sql",
  "utf8",
);
const assignmentSchemaMigration = readFileSync(
  "supabase/migrations/20260809193000_eva_finance_v11_unified_core.sql",
  "utf8",
);
const policyBody = (policyName: string) => {
  const start = migration.lastIndexOf(`create policy ${policyName}`);
  const end = migration.indexOf(";", start) + 1;
  return start >= 0 && end > start ? migration.slice(start, end) : "";
};

const definitionCount = (qualifiedName: string) => {
  const escapedName = qualifiedName.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  const definition = new RegExp(
    `^\\s*create(?:\\s+or\\s+replace)?\\s+function\\s+${escapedName}\\s*\\(`,
    "gim",
  );
  return [...migration.matchAll(definition)].length;
};

const finalFunctionStart = migration.lastIndexOf(
  "create or replace function private.crm_franchise_lead_visible",
);
const finalFunctionEnd = migration.indexOf("$$;", finalFunctionStart) + 3;
const visibilityFunction = migration.slice(finalFunctionStart, finalFunctionEnd);
const queueFunctionStart = migration.lastIndexOf(
  "create or replace function private.crm_franchise_queue_lead_visible",
);
const queueFunctionEnd = migration.indexOf("$$;", queueFunctionStart) + 3;
const queueFunction = migration.slice(queueFunctionStart, queueFunctionEnd);
const capabilityFunctionStart = capabilitiesMigration.lastIndexOf(
  "create or replace function private.eva_effective_capabilities",
);
const capabilityFunctionEnd = capabilitiesMigration.indexOf("$$;", capabilityFunctionStart) + 3;
const capabilityFunction = capabilitiesMigration.slice(
  capabilityFunctionStart,
  capabilityFunctionEnd,
);
const unitScopeFunctionStart = unitScopeMigration.indexOf(
  "create or replace function private.eva_business_unit_has_assigned_scope",
);
const unitScopeFunctionEnd = unitScopeMigration.indexOf("$$;", unitScopeFunctionStart) + 3;
const unitScopeFunction = unitScopeMigration.slice(unitScopeFunctionStart, unitScopeFunctionEnd);
const unitAccessFunctionStart = unitScopeMigration.indexOf(
  "create or replace function private.eva_business_unit_can_access_scoped",
);
const unitAccessFunctionEnd = unitScopeMigration.indexOf("$$;", unitAccessFunctionStart) + 3;
const unitAccessFunction = unitScopeMigration.slice(unitAccessFunctionStart, unitAccessFunctionEnd);
const assignmentTableStart = assignmentSchemaMigration.indexOf(
  "create table if not exists private.eva_lead_commercial_assignments",
);
const assignmentTableEnd = assignmentSchemaMigration.indexOf("\n);", assignmentTableStart) + 3;
const assignmentTable = assignmentSchemaMigration.slice(assignmentTableStart, assignmentTableEnd);

describe("CRM franchise lead visibility static contract", () => {
  it("fails closed for a company member who has no access to the franchise unit behind a queue lead", () => {
    expect(visibilityFunction).toContain("if p_business_unit_id is not null then");
    expect(visibilityFunction).toContain("private.eva_business_unit_can_access_scoped(");
    expect(visibilityFunction).toContain("return private.crm_franchise_queue_lead_visible(");
    expect(visibilityFunction).toContain(
      "and u.unit_type in ('franchise_external','franchise_like')",
    );
    expect(queueFunction).toContain("private.eva_business_unit_can_access_scoped(");
    expect(queueFunction).toContain("m.seller_user_id=auth.uid() and m.active");
  });

  it("requires an assigned unit or active queue membership for a franchised user without global scope", () => {
    expect(visibilityFunction).toContain("v_own and not v_all");
    expect(visibilityFunction).toContain("if exists(select 1 from public.crm_leads l");
    expect(visibilityFunction).toContain(
      "private.crm_franchise_queue_lead_visible(p_empresa_id,p_lead_id,null)",
    );
    expect(visibilityFunction).toContain("return true;");
  });

  it("denies own-only franchise actors unassigned internal and AI leads before company fallback", () => {
    const ownOnlyStart = visibilityFunction.indexOf("if v_own and not v_all");
    const privilegedStart = visibilityFunction.indexOf("if v_all or private.crm_is_empresa_admin");
    const companyFallback = visibilityFunction.lastIndexOf("return true;");
    const ownOnlyBranch = visibilityFunction.slice(ownOnlyStart, privilegedStart);

    expect(ownOnlyStart).toBeGreaterThan(-1);
    expect(ownOnlyBranch).toContain(
      "return exists(select 1 from private.eva_lead_commercial_assignments a",
    );
    expect(ownOnlyBranch).toContain(
      "or private.crm_franchise_queue_lead_visible(p_empresa_id,p_lead_id,null)",
    );
    expect(companyFallback).toBeGreaterThan(privilegedStart);
    expect(ownOnlyStart).toBeLessThan(companyFallback);
  });

  it("maps own scope only to franchise actors, while internal sellers lack the capability", () => {
    expect(capabilityFunction).toContain(
      "union all select 'franchise.own.read' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='franchise_manager')",
    );
    expect(capabilityFunction).toContain("role::text in ('sales_manager','supervisor','seller')");
    expect(capabilityFunction).not.toContain(
      "union all select 'franchise.own.read' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='seller')",
    );

    const sellerTemplate =
      capabilityTemplatesMigration.match(/\('seller', array\[([^\]]+)\]\)/)?.[1] ?? "";
    const franchiseTemplate =
      capabilityTemplatesMigration.match(/\('franchise_owner', array\[([^\]]+)\]\)/)?.[1] ?? "";
    expect(sellerTemplate).not.toContain("franchise.own.read");
    expect(franchiseTemplate).toContain("franchise.own.read");
    expect(capabilityFunction).toContain(
      "select '*' where private.eva_is_c_level_owner(p_user_id)",
    );
  });

  it("allows exactly the active unit in an actor's own scope and rejects inactive, foreign, or ambiguous scope", () => {
    expect(assignmentTable).toContain("unique (lead_id)");
    expect(unitScopeFunction).toContain("unit.active");
    expect(unitScopeFunction).toContain("unit.franchise_owner_user_id = p_user_id");
    expect(unitScopeFunction).toContain("unit.supervisor_user_id = p_user_id");
    expect(unitAccessFunction).toContain("p_own_capability");
    expect(unitAccessFunction).toContain("private.eva_business_unit_has_assigned_scope(");

    const ownOnlyBranch = visibilityFunction.slice(
      visibilityFunction.indexOf("if v_own and not v_all"),
      visibilityFunction.indexOf("if v_all or private.crm_is_empresa_admin"),
    );
    expect(ownOnlyBranch).toContain("unit.active");
    expect(ownOnlyBranch).toContain("unit.unit_type in ('franchise_external','franchise_like')");
    expect(queueFunction).toContain("u.active");
    expect(queueFunction).toContain("mapped.source_commercial_team_id=q.commercial_team_id)=1");
  });

  it("preserves company isolation and explicit C-Level/global authorization", () => {
    expect(visibilityFunction).toContain("private.crm_has_empresa_access(p_empresa_id)");
    expect(visibilityFunction).toContain("private.eva_finance_is_c_level(p_empresa_id)");
    expect(visibilityFunction).toContain("v_all or private.crm_is_empresa_admin(p_empresa_id)");
    expect(visibilityFunction.indexOf("if v_all or private.crm_is_empresa_admin")).toBeLessThan(
      visibilityFunction.indexOf("-- A company member without global franchise access"),
    );
  });

  it("fails closed for franchise queues with missing, inactive, or ambiguous unit mappings", () => {
    expect(visibilityFunction).toContain("team.franchise_user_id is not null");
    expect(visibilityFunction).toContain(
      "mapped.unit_type in ('franchise_external','franchise_like')",
    );
    expect(visibilityFunction).toContain(
      "return private.crm_franchise_queue_lead_visible(p_empresa_id,p_lead_id,null)",
    );

    expect(queueFunction).toContain("mapped.source_commercial_team_id=q.commercial_team_id)=1");
    expect(queueFunction).toContain("u.active");
    expect(queueFunction).not.toContain(
      "mapped.source_commercial_team_id=q.commercial_team_id and mapped.active",
    );
  });

  it("preserves internal inbound queues, Fluxo Digital origins, and unqueued AI leads", () => {
    expect(inboundLead).toContain("lead_queue_id: defaultInboundQueueId");
    expect(inboundLead).toContain("source: input.source");
    expect(inboundQueueMigration).toContain("crm_sellers_view_claimable_queued_leads");
    expect(migration).toContain("p_attendant_type='ai'");
    expect(migration).toContain("o.source)=btrim(p_origin_source)");

    expect(visibilityFunction).not.toContain("q.commercial_team_id is null");
    expect(visibilityFunction).not.toContain(
      "not exists(select 1 from private.eva_business_units mapped",
    );
    expect(visibilityFunction).not.toContain("routing_source");
    expect(visibilityFunction).not.toContain("crm_lead_origins");
    expect(visibilityFunction).toContain("l.lead_queue_id=q.id");
    expect(visibilityFunction).toContain("l.claimed_from_queue_id=q.id");
    expect(visibilityFunction.lastIndexOf("return true;")).toBeGreaterThan(
      visibilityFunction.indexOf(
        "-- Classify a queue as franchise-scoped only from canonical franchise evidence",
      ),
    );
  });

  it("defines every CRM authority once and keeps the multi-unit UI RPC signature", () => {
    for (const functionName of [
      "private.crm_franchise_queue_lead_visible",
      "private.crm_franchise_lead_visible",
      "public.crm_actor_has_franchise_read_scope",
      "public.crm_actor_has_company_crm_read",
      "public.crm_get_lead_business_unit_options",
      "public.crm_search_leads",
      "public.crm_lead_finance_status_matches",
      "public.crm_lead_franchise_attendant_matches",
      "public.crm_lead_franchise_attendant_matches_any",
      "public.crm_lead_finance_status_matches_any",
      "public.crm_search_lead_visible",
      "public.crm_search_leads_filtered",
    ]) {
      expect(definitionCount(functionName), `${functionName} definition count`).toBe(1);
    }

    const filteredArguments = migration.match(
      /create function public\.crm_search_leads_filtered\(([\s\S]*?)\) returns setof public\.crm_leads/,
    )?.[1];
    expect(filteredArguments).toBeDefined();
    expect(filteredArguments).toContain("p_business_unit_ids uuid[]");
    expect(filteredArguments).toContain("p_after_created_at timestamptz");
    expect(filteredArguments).toContain("p_after_id uuid");
    expect(filteredArguments).not.toMatch(/p_business_unit_id\s+uuid(?:\s*,|\s*$)/);
  });

  it("keeps authenticated RLS policies behind public actor-checked bridges", () => {
    for (const policyName of [
      "crm_franchise_lead_read_scope",
      "crm_privileged_company_leads_select",
      "crm_company_capability_pipeline_select",
      "crm_company_capability_pipeline_stages_select",
      "crm_franchise_assigned_leads_select",
    ]) {
      const body = policyBody(policyName);
      expect(body, `${policyName} policy`).not.toBe("");
      expect(body, `${policyName} must not resolve private schema`).not.toContain("private.");
    }
    expect(policyBody("crm_franchise_lead_read_scope")).toContain(
      "public.crm_search_lead_visible(empresa_id, id, assigned_seller_id)",
    );
    const companyRead = migration.slice(
      migration.indexOf("create or replace function public.crm_actor_has_company_crm_read"),
      migration.indexOf(
        "$$;",
        migration.indexOf("create or replace function public.crm_actor_has_company_crm_read"),
      ) + 3,
    );
    expect(companyRead).toContain("auth.uid() is not null");
    expect(companyRead).toContain("private.crm_has_empresa_access(p_empresa_id)");
    expect(companyRead).toContain("private.crm_is_empresa_admin(p_empresa_id)");
    expect(companyRead).toContain("private.eva_finance_is_c_level(p_empresa_id)");
  });
});
