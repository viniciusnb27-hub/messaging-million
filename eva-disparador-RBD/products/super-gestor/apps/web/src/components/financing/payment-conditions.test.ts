import { describe, expect, it } from "vitest";
import { chargeTermsPayload } from "../../lib/asset-operations";
import {
  buildInstallmentPreview,
  defaultPaymentConditions,
  resolveChargeTerms,
  resolveSalePaymentPlan,
  type PaymentConditionsDraft,
} from "./payment-conditions";

function saleDraft(overrides: Partial<PaymentConditionsDraft> = {}): PaymentConditionsDraft {
  return {
    ...defaultPaymentConditions("sale"),
    firstDueDate: "2026-11-10",
    ...overrides,
  };
}

describe("resolveChargeTerms", () => {
  it("venda parcelada com juros usa Tabela Price", () => {
    const terms = resolveChargeTerms(
      saleDraft({
        financingMonthlyRate: "1,99",
        lateFee: "2",
        lateInterestMonthly: "1",
        graceDays: "3",
        earlyPaymentDiscount: "0,5",
      }),
      "sale",
    );
    expect(chargeTermsPayload(terms)).toEqual({
      financingMonthlyRateBasisPoints: 199,
      amortizationMethod: "PRICE",
      lateFeeBasisPoints: 200,
      lateInterestMonthlyBasisPoints: 100,
      graceDays: 3,
      earlyPaymentDiscountBasisPoints: 50,
    });
  });

  it("venda sem juros usa LINEAR", () => {
    const terms = resolveChargeTerms(saleDraft({ financingMonthlyRate: "0" }), "sale");
    expect(terms.amortizationMethod).toBe("LINEAR");
    expect(terms.financingMonthlyRateBasisPoints).toBe(0);
  });

  it("venda à vista ignora juros do parcelamento", () => {
    const terms = resolveChargeTerms(
      saleDraft({ paymentMode: "CASH", financingMonthlyRate: "3" }),
      "sale",
    );
    expect(terms.financingMonthlyRateBasisPoints).toBe(0);
    expect(terms.amortizationMethod).toBe("LINEAR");
  });

  it("locação nunca tem juros de parcelamento nem desconto", () => {
    const terms = resolveChargeTerms(
      {
        ...defaultPaymentConditions("rental"),
        financingMonthlyRate: "5",
        earlyPaymentDiscount: "10",
        lateFee: "10",
        lateInterestMonthly: "2",
        graceDays: "5",
      },
      "rental",
    );
    expect(terms).toEqual({
      financingMonthlyRateBasisPoints: 0,
      amortizationMethod: "LINEAR",
      lateFeeBasisPoints: 1_000,
      lateInterestMonthlyBasisPoints: 200,
      graceDays: 5,
      earlyPaymentDiscountBasisPoints: 0,
    });
  });

  it("rejeita carência acima de 90 dias e juros acima de 20% a.m.", () => {
    expect(() => resolveChargeTerms(saleDraft({ graceDays: "91" }), "sale")).toThrow(
      "Carência: informe um valor entre 0 e 90.",
    );
    expect(() => resolveChargeTerms(saleDraft({ financingMonthlyRate: "21" }), "sale")).toThrow(
      "Juros do parcelamento: o máximo é 20%.",
    );
  });
});

describe("resolveSalePaymentPlan", () => {
  it("desconta a entrada do principal e parcela mensalmente", () => {
    const plan = resolveSalePaymentPlan(
      saleDraft({ downPayment: "10.000,00", installmentCount: "24" }),
      "58.000,00",
    );
    expect(plan).toMatchObject({
      saleMode: "INSTALLMENT",
      salePriceCents: 5_800_000n,
      downPaymentCents: 1_000_000n,
      principalCents: 4_800_000n,
      installmentCount: 24,
      frequency: "MONTHLY",
    });
  });

  it("à vista gera uma única cobrança do preço cheio", () => {
    const plan = resolveSalePaymentPlan(
      saleDraft({ paymentMode: "CASH", downPayment: "1.000,00", installmentCount: "10" }),
      "58.000,00",
    );
    expect(plan).toMatchObject({
      saleMode: "CASH",
      downPaymentCents: 0n,
      principalCents: 5_800_000n,
      installmentCount: 1,
      frequency: "ONCE",
    });
  });

  it("explica o que falta em português", () => {
    expect(() => resolveSalePaymentPlan(saleDraft(), "")).toThrow("Informe o preço da venda.");
    expect(() => resolveSalePaymentPlan(saleDraft({ firstDueDate: "" }), "1.000,00")).toThrow(
      "Informe a data da primeira parcela.",
    );
    expect(() =>
      resolveSalePaymentPlan(saleDraft({ downPayment: "1.000,00" }), "1.000,00"),
    ).toThrow("A entrada deve ser menor que o preço da venda.");
    expect(() => resolveSalePaymentPlan(saleDraft({ installmentCount: "0" }), "1.000,00")).toThrow(
      "Número de parcelas: informe um valor entre 1 e 120.",
    );
  });
});

describe("buildInstallmentPreview", () => {
  it("soma total pago e total de juros a partir do cronograma do domínio", () => {
    const preview = buildInstallmentPreview(
      saleDraft({ downPayment: "2.000,00", installmentCount: "12", financingMonthlyRate: "1,99" }),
      "12.000,00",
    );
    if (preview.status !== "ready") throw new Error(preview.message);
    const installmentsTotal = preview.schedule.reduce((sum, item) => sum + item.amountCents, 0n);
    const principalTotal = preview.schedule.reduce((sum, item) => sum + item.principalCents, 0n);
    expect(principalTotal).toBe(1_000_000n);
    expect(preview.summary.totalPaidCents).toBe(200_000n + installmentsTotal);
    expect(preview.summary.totalInterestCents).toBe(installmentsTotal - 1_000_000n);
    expect(preview.summary.totalInterestCents > 0n).toBe(true);
  });

  it("devolve mensagem quando o formulário está incompleto", () => {
    expect(buildInstallmentPreview(saleDraft(), "")).toEqual({
      status: "invalid",
      message: "Informe o preço da venda.",
    });
  });
});
