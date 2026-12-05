import { describe, expect, it } from "vitest";
import { defaultPaymentConditions, resolveChargeTerms } from "./payment-conditions";
import { suggestedChargeTerms } from "./tenant-charge-terms";

const celomar = {
  metadata: {
    chargeTermsDefaults: {
      status: "SUGGESTION_PENDING_CLIENT_APPROVAL",
      defaults: {
        vehicleSale: {
          financingMonthlyRateBasisPoints: 199,
          amortizationMethod: "PRICE",
          lateFeeBasisPoints: 200,
          lateInterestMonthlyBasisPoints: 100,
          graceDays: 0,
          earlyPaymentDiscountBasisPoints: 0,
        },
        vehicleRental: {
          financingMonthlyRateBasisPoints: 0,
          lateFeeBasisPoints: 300,
          lateInterestMonthlyBasisPoints: 150,
          graceDays: 2,
        },
      },
    },
  },
};

describe("sugestões de juros e taxas do tenant", () => {
  it("pré-preenche a venda com 1,99% a.m., multa 2% e mora 1%", () => {
    const draft = defaultPaymentConditions("sale", suggestedChargeTerms(celomar, "vehicleSale"));
    expect(draft).toMatchObject({
      financingMonthlyRate: "1,99",
      lateFee: "2",
      lateInterestMonthly: "1",
      graceDays: "0",
    });
    expect(resolveChargeTerms(draft, "sale")).toMatchObject({
      financingMonthlyRateBasisPoints: 199,
      amortizationMethod: "PRICE",
    });
  });

  it("locação nunca recebe juros de parcelamento, só multa, mora e carência", () => {
    const draft = defaultPaymentConditions(
      "rental",
      suggestedChargeTerms(celomar, "vehicleRental"),
    );
    expect(draft).toMatchObject({
      financingMonthlyRate: "0",
      lateFee: "3",
      lateInterestMonthly: "1,5",
      graceDays: "2",
    });
  });

  it("sem sugestão (Luto Cruzeiro) mantém os padrões genéricos", () => {
    expect(suggestedChargeTerms({ metadata: {} }, "vehicleSale")).toBeUndefined();
    expect(suggestedChargeTerms({}, "vehicleSale")).toBeUndefined();
    expect(defaultPaymentConditions("sale")).toMatchObject({
      financingMonthlyRate: "0",
      lateFee: "2",
      lateInterestMonthly: "1",
    });
  });

  it("ignora valores inválidos ou fora dos limites", () => {
    const broken = {
      metadata: {
        chargeTermsDefaults: {
          defaults: {
            vehicleSale: { financingMonthlyRateBasisPoints: 9999, lateFeeBasisPoints: -1 },
          },
        },
      },
    };
    expect(suggestedChargeTerms(broken, "vehicleSale")).toBeUndefined();
  });
});
