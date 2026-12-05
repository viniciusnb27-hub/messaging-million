import fs from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";
import { EMPTY_CRM_FILTERS, normalizeCrmSearch, toCrmSearchArgs } from "@/components/crm/data";

const migrationPath = path.resolve(
  process.cwd(),
  "supabase/migrations/20260731073940_crm_current_safe_consolidation.sql",
);

describe("current CRM consolidation", () => {
  it("normalizes and bounds user search before calling the server", () => {
    expect(normalizeCrmSearch("  Maria   da Silva  ")).toBe("Maria da Silva");
    expect(normalizeCrmSearch("x".repeat(200))).toHaveLength(120);
  });

  it("maps list filters to the additive search RPC", () => {
    expect(
      toCrmSearchArgs("pipeline-1", {
        ...EMPTY_CRM_FILTERS,
        search: "  11999990000 ",
        stageId: "stage-1",
        lifecycleStatus: "qualified",
      }),
    ).toEqual({
      p_pipeline_id: "pipeline-1",
      p_search: "11999990000",
      p_stage_id: "stage-1",
      p_seller_id: null,
      p_lifecycle_status: "qualified",
      p_limit: 1000,
      p_offset: 0,
    });
  });

  it("extends the canonical model without CRM2 workspaces", () => {
    const sql = fs.readFileSync(migrationPath, "utf8");

    expect(sql).toContain("returns setof public.crm_leads");
    expect(sql).toContain("public.crm_lead_identities");
    expect(sql).toContain("public.crm_lead_audit_events");
    expect(sql).toContain("private.crm_has_empresa_access");
    expect(sql).toContain("security invoker");
    expect(sql).not.toMatch(
      /create table(?: if not exists)? public\.(?:workspaces|crm2_|crm_contacts)/i,
    );
  });

  it("keeps timeline and duplicate lookup tenant-gated", () => {
    const sql = fs.readFileSync(migrationPath, "utf8");

    expect(sql).toContain("public.crm_get_lead_timeline");
    expect(sql).toContain("private.crm_get_lead_timeline");
    expect(sql).toContain("public.crm_find_lead_duplicates");
    expect(sql.match(/private\.crm_has_empresa_access/g)?.length).toBeGreaterThanOrEqual(2);
    expect(sql).toContain("revoke all on function public.crm_get_lead_timeline");
    expect(sql).toContain("revoke all on function public.crm_find_lead_duplicates");
    expect(sql).toMatch(
      /create or replace function public\.crm_get_lead_timeline[\s\S]*?security invoker/i,
    );
  });
});

describe("CRM: recarga por tempo real", () => {
  it("junta as mudanças de lead numa só recarga em vez de recarregar a cada evento", async () => {
    const { readFileSync } = await import("node:fs");
    const source = readFileSync("src/pages/CrmPage.tsx", "utf8");
    expect(source).toContain("REALTIME_REFRESH_MS");
    expect(source).toMatch(/if \(refreshTimerRef\.current\) return;/);
  });
});
