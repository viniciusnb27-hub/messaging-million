import { describe, expect, it } from "vitest";
import { isComingSoonPlan } from "@/lib/eva/mobimedical-plan-coming-soon";
import { EDEN_VENDEDORA_TEXT } from "../../supabase/functions/_shared/eden-vendedora.generated.ts";

describe("NR-1 em breve (D32)", () => {
  it("marks NR-1 offers as coming soon in the CRM plans screen", () => {
    expect(isComingSoonPlan({ name: "NR-1 Saude Mental" })).toBe(true);
    expect(isComingSoonPlan({ name: "P.A. + NR-1" })).toBe(true);
    expect(isComingSoonPlan({ name: "Combo nr1" })).toBe(true);
    expect(isComingSoonPlan({ name: "P.A. Individual" })).toBe(false);
    expect(isComingSoonPlan({ name: "P.A. Familiar 89,90 - titular + 2 dependentes" })).toBe(false);
  });

  it("tells the AI seller NR-1 is em breve and gives it no NR-1 price", () => {
    expect(EDEN_VENDEDORA_TEXT).toContain("NR-1: em breve");
    expect(EDEN_VENDEDORA_TEXT).not.toMatch(/NR-1[^\n]*R\$\s?\d/);
    expect(EDEN_VENDEDORA_TEXT).not.toContain("29,90");
  });
});
