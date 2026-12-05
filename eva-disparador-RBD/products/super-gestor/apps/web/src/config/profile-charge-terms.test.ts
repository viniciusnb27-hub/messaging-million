import { describe, expect, it } from "vitest";
import celomarTenant from "../../../../tenants/celomar-patrimonio.json";
import celomarRules from "../../../../config/tenants/celomar-patrimonio/business-rules.json";
import { suggestedChargeTerms } from "../components/financing/tenant-charge-terms";
import { withProfileChargeTerms } from "./profile-charge-terms";

describe("withProfileChargeTerms", () => {
  it("leva as sugestões do Celomar (1,99% a.m., multa 2%, mora 1%) para o perfil celomar", () => {
    const tenant = withProfileChargeTerms(celomarTenant, celomarRules, "rules.json") as {
      metadata: Record<string, unknown>;
    };
    expect(suggestedChargeTerms(tenant, "vehicleSale")).toMatchObject({
      financingMonthlyRateBasisPoints: 199,
      lateFeeBasisPoints: 200,
      lateInterestMonthlyBasisPoints: 100,
    });
    expect(suggestedChargeTerms(tenant, "vehicleRental")).toMatchObject({
      financingMonthlyRateBasisPoints: 0,
    });
  });

  it("não sobrescreve sugestões já presentes nem inventa quando não há regras", () => {
    const existing = { metadata: { chargeTermsDefaults: { defaults: {} } } };
    expect(withProfileChargeTerms(existing, celomarRules, "rules.json")).toBe(existing);
    const plain = { metadata: {} };
    expect(withProfileChargeTerms(plain, {}, "rules.json")).toBe(plain);
  });
});
