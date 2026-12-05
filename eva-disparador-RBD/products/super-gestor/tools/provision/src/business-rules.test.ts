import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { parseTenantConfig } from "@yatta/tenant-config";
import {
  chargeTermsDefaultsFromRules,
  loadChargeTermsDefaults,
  withChargeTermsDefaults,
} from "./business-rules.js";

function readJson(relative: string): unknown {
  return JSON.parse(readFileSync(new URL(`../../../${relative}`, import.meta.url), "utf8"));
}

describe("padrões sugeridos de juros e taxas", () => {
  it("lê os padrões do Celomar: venda 1,99% a.m. Price, locação sem juros, multa 2% e mora 1%", async () => {
    const defaults = await loadChargeTermsDefaults("celomar-patrimonio");
    expect(defaults?.status).toBe("SUGGESTION_PENDING_CLIENT_APPROVAL");
    expect(defaults?.source).toBe("config/tenants/celomar-patrimonio/business-rules.json");
    expect(defaults?.defaults.vehicleSale).toEqual({
      financingMonthlyRateBasisPoints: 199,
      amortizationMethod: "PRICE",
      lateFeeBasisPoints: 200,
      lateInterestMonthlyBasisPoints: 100,
      graceDays: 0,
      earlyPaymentDiscountBasisPoints: 0,
    });
    expect(defaults?.defaults.vehicleRental?.financingMonthlyRateBasisPoints).toBe(0);
    expect(defaults?.defaults.manualCharge?.lateFeeBasisPoints).toBe(200);
  });

  it("não acrescenta nada para tenants sem chargeTerms (Luto Cruzeiro)", async () => {
    expect(await loadChargeTermsDefaults("luto-cruzeiro")).toBeUndefined();
    expect(await loadChargeTermsDefaults("tenant-que-nao-existe")).toBeUndefined();
  });

  it("grava em metadata sem quebrar o schema do tenant", async () => {
    const config = parseTenantConfig(readJson("tenants/celomar-patrimonio.json"));
    const enriched = withChargeTermsDefaults(
      config,
      await loadChargeTermsDefaults("celomar-patrimonio"),
    );
    expect(enriched.metadata).toMatchObject({
      focus: "VEHICLES",
      chargeTermsDefaults: { defaults: { vehicleSale: { financingMonthlyRateBasisPoints: 199 } } },
    });
    expect(config.metadata).not.toHaveProperty("chargeTermsDefaults");
    expect(parseTenantConfig(JSON.parse(JSON.stringify(enriched)))).toEqual(enriched);
  });

  it("recusa valores fora dos limites do domínio", () => {
    expect(() =>
      chargeTermsDefaultsFromRules(
        {
          chargeTerms: {
            suggestedDefaults: {
              vehicleSale: {
                financingMonthlyRateBasisPoints: 5000,
                lateFeeBasisPoints: 200,
                lateInterestMonthlyBasisPoints: 100,
              },
            },
          },
        },
        "teste",
      ),
    ).toThrow(/financingMonthlyRateBasisPoints/);
    expect(chargeTermsDefaultsFromRules({ chargeTerms: {} }, "teste")).toBeUndefined();
  });
});
