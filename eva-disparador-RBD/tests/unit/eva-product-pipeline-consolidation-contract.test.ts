import fs from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";

const root = process.cwd();
const migration = fs.readFileSync(
  path.join(root, "supabase/migrations/20260909025515_eva_product_pipeline_consolidation.sql"),
  "utf8",
);
const crmPage = fs.readFileSync(path.join(root, "src/pages/CrmPage.tsx"), "utf8");
const wizard = fs.readFileSync(path.join(root, "src/components/wizard/WizardStep6.tsx"), "utf8");
const inbound = fs.readFileSync(
  path.join(root, "supabase/functions/crm-inbound-lead/index.ts"),
  "utf8",
);

describe("product pipeline consolidation", () => {
  it("archives the empty legacy MobiMedical pipeline instead of deleting it", () => {
    expect(migration).toContain("add column if not exists archived_at timestamptz");
    expect(migration).toContain("merged_into_id = v_canonical_id");
    expect(migration).toContain("Legacy MobiMedical pipeline is not empty");
    expect(migration).not.toMatch(/delete\s+from\s+public\.pipelines/i);
  });

  it("creates distinct inactive-by-default product funnels without touching their leads", () => {
    expect(migration).toContain("'FREEMOBI'");
    expect(migration).toContain("'PRECIFICAKM'");
    expect(migration).toContain("pipelines_one_active_product_per_empresa_idx");
    expect(migration).not.toMatch(/update\s+public\.crm_leads/i);
  });

  it("skips reconciliation only when the stable tenant is absent from a schema-only database", () => {
    expect(migration).toContain("from public.crm_empresas\n    where id = v_empresa_id");
    expect(migration).toContain("Skipping MobiMedical pipeline consolidation");
    expect(migration).toContain("return;");
  });

  it("hides archived funnels from CRM and agent setup, including inbound resolution", () => {
    expect(crmPage).toContain('.is("archived_at", null).order("position")');
    expect(wizard).toContain('.is("archived_at", null).order("position")');
    expect(inbound.match(/\.is\("archived_at", null\)/g)?.length).toBeGreaterThanOrEqual(2);
  });
});
