import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";
const root = process.cwd();
const edge = await readFile(
  resolve(root, "supabase/functions/eva-finance-mobimedical-plan-offers/index.ts"),
  "utf8",
);
const migration = await readFile(
  resolve(root, "supabase/migrations/20260908033946_eva_finance_mobimedical_offer_lifecycle.sql"),
  "utf8",
);
describe("MobiMedical plan commands", () => {
  it("forwards the authenticated actor to service-only commands without effects", () => {
    expect(edge).toContain("await requireUser(request)");
    expect(edge).toContain("p_actor_user_id: actor.id");
    expect(edge).toContain("externalEffects: false");
    expect(edge).not.toContain("asaas");
    expect(edge).not.toContain("fetch(");
  });
  it("keeps edits paused, scoped and invalidates a former sale binding", () => {
    expect(migration).toContain(
      "legacy_source in ('gestor_clinica_catalog','eva_mobimedical_plan_control')",
    );
    expect(migration).toContain("active=false,sale_product_id=null,sale_approval=null");
    expect(migration).toContain("'eva_mobimedical_plan_control'");
  });
  it("activates atomically through the existing binding authority with infinity validity", () => {
    expect(migration).toContain("eva_finance_approve_offer_sale_binding");
    expect(migration).toContain("'infinity'::timestamptz");
    expect(migration).toContain("finance.mobimedical.offer.pause");
  });
});
