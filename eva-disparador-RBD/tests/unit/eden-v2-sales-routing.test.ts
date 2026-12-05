import { describe, expect, it } from "vitest";
import {
  decideSalesRoute,
  edenV2PromptBlock,
  isEdenV2Agent,
  looksLikeDiscountOffer,
  parseLives,
} from "../../supabase/functions/_shared/eden-v2.ts";
import {
  formatClinicPrice,
  formatClinicPricingList,
} from "../../supabase/functions/_shared/clinic-pricing.ts";

describe("Éden v2 per-agent switch", () => {
  it("is off unless the agent id is listed", () => {
    expect(isEdenV2Agent("a1", undefined)).toBe(false);
    expect(isEdenV2Agent("a1", "")).toBe(false);
    expect(isEdenV2Agent("a1", "a2, a1 ")).toBe(true);
    expect(isEdenV2Agent(null, "a1")).toBe(false);
  });

  it("puts the approved sheets in the prompt", () => {
    const block = edenV2PromptBlock();
    expect(block).toContain("FICHAS APROVADAS DA EMPRESA");
    expect(block).toContain("Quem vende");
    expect(block).not.toContain("Contrato com a LSX");
  });
});

describe("Éden v2 sales routing", () => {
  it("parses lives from free text", () => {
    expect(parseLives("12 vidas")).toBe(12);
    expect(parseLives("cinco")).toBeNull();
    expect(parseLives("0")).toBeNull();
  });

  it("sends companies with 5+ lives to a human", () => {
    expect(decideSalesRoute({ tipo_cliente: "empresa", vidas: "5" })).toEqual({
      transfer: true,
      reason: "empresa_5_ou_mais_vidas",
    });
    expect(decideSalesRoute({ tipo_cliente: "pj", vidas: 40 }).reason).toBe(
      "empresa_5_ou_mais_vidas",
    );
  });

  it("keeps companies with 1 to 4 lives and families up to 5 people with the AI (portal)", () => {
    expect(decideSalesRoute({ tipo_cliente: "empresa", vidas: "4" }).transfer).toBe(false);
    expect(decideSalesRoute({ tipo_cliente: "empresa", vidas: "1" }).transfer).toBe(false);
    expect(decideSalesRoute({ tipo_cliente: "pf", vidas: "4" }).transfer).toBe(false);
    expect(decideSalesRoute({ tipo_cliente: "mei", vidas: "5" }).transfer).toBe(false);
  });

  it("sends families above what the portal sells to a human", () => {
    expect(decideSalesRoute({ tipo_cliente: "pf", vidas: "6" })).toEqual({
      transfer: true,
      reason: "familia_acima_do_portal",
    });
  });

  it("keeps people and MEI with up to 3 lives with the AI", () => {
    expect(decideSalesRoute({ tipo_cliente: "pf", vidas: "3" }).transfer).toBe(false);
    expect(decideSalesRoute({ tipo_cliente: "mei", vidas: "1" }).transfer).toBe(false);
    expect(decideSalesRoute({ vidas: "12" }).transfer).toBe(false);
    expect(decideSalesRoute(null).transfer).toBe(false);
  });

  it("flags discount language", () => {
    expect(looksLikeDiscountOffer("Consigo um desconto para você")).toBe(true);
    expect(looksLikeDiscountOffer("de R$149 por R$99")).toBe(true);
    expect(looksLikeDiscountOffer("O Individual custa R$39,90 por mês")).toBe(false);
  });
});

describe("clinic consultation prices", () => {
  it("shows full and subscriber prices without a fake promotion", () => {
    expect(formatClinicPrice({ original_price: 149.9, promo_price: 99.9 })).toBe(
      "R$149,90; assinante: R$99,90",
    );
    expect(formatClinicPrice({ original_price: 75, promo_price: 75 })).toBe("R$75,00");
    expect(
      formatClinicPricingList([
        { label: "Psicólogo e Nutricionista", original_price: 75, promo_price: 49.9 },
      ]),
    ).toBe("- Psicólogo e Nutricionista: R$75,00; assinante: R$49,90");
    expect(formatClinicPricingList([])).toBe("Nenhuma regra de preço configurada.");
  });
});
