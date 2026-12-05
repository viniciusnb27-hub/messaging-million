import { describe, expect, it } from "vitest";
import { isCheckoutEffectsEnabled } from "../../supabase/functions/_shared/finance-sale-checkout-command.ts";

const empresaId = "11111111-1111-4111-8111-111111111111";
const allowed = JSON.stringify([{ empresaId, productCode: "MOBIMEDICAL", enabled: true }]);

describe("tenant/product checkout authorization", () => {
  it("permits only the exact enabled tenant/product without global external-effect flags", () => {
    expect(
      isCheckoutEffectsEnabled(
        {
          EVA_ASAAS_CHECKOUT_ENABLED: "true",
          EVA_ASAAS_CHECKOUT_AUTHORIZATIONS: allowed,
          EXTERNAL_EFFECTS: "false",
          EVA_EXTERNAL_EFFECTS: "false",
        },
        empresaId,
        "MOBIMEDICAL",
      ),
    ).toBe(true);
  });

  it("fails closed for a different product, tenant, duplicate, or malformed authorization", () => {
    expect(
      isCheckoutEffectsEnabled(
        { EVA_ASAAS_CHECKOUT_ENABLED: "true", EVA_ASAAS_CHECKOUT_AUTHORIZATIONS: allowed },
        empresaId,
        "OTHER_PRODUCT",
      ),
    ).toBe(false);
    expect(
      isCheckoutEffectsEnabled(
        { EVA_ASAAS_CHECKOUT_ENABLED: "true", EVA_ASAAS_CHECKOUT_AUTHORIZATIONS: allowed },
        "22222222-2222-4222-8222-222222222222",
        "MOBIMEDICAL",
      ),
    ).toBe(false);
    expect(
      isCheckoutEffectsEnabled(
        {
          EVA_ASAAS_CHECKOUT_ENABLED: "true",
          EVA_ASAAS_CHECKOUT_AUTHORIZATIONS: JSON.stringify([
            { empresaId, productCode: "MOBIMEDICAL", enabled: true },
            { empresaId, productCode: "MOBIMEDICAL", enabled: true },
          ]),
        },
        empresaId,
        "MOBIMEDICAL",
      ),
    ).toBe(false);
  });
});
