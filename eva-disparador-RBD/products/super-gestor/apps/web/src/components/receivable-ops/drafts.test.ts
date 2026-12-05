import { describe, expect, it } from "vitest";
import type { ReceivablePlanSummary } from "../../lib/receivable-operations";
import {
  centsToInput,
  defaultRenegotiationDraft,
  defaultStandaloneDraft,
  resolveRenegotiation,
  resolveStandaloneCharge,
  todayIso,
} from "./drafts";

const TODAY = "2026-10-17";

function plan(overrides: Partial<ReceivablePlanSummary> = {}): ReceivablePlanSummary {
  return {
    id: "plan-1",
    scheduleType: "VEHICLE_SALE",
    status: "ACTIVE",
    agreementId: "agreement-1",
    agreementNumber: "VDA-000151",
    agreementType: "VEHICLE_SALE",
    counterpartyId: "counterparty-1",
    customer: "Carlos Almeida",
    assetId: "asset-1",
    assetName: "Onix",
    chargeCategory: null,
    description: null,
    principalCents: 1_000_000n,
    installmentCount: 6,
    financingMonthlyRateBasisPoints: 199,
    lateFeeBasisPoints: 200,
    lateInterestMonthlyBasisPoints: 100,
    graceDays: 3,
    earlyPaymentDiscountBasisPoints: 0,
    openInstallments: 4,
    overdueInstallments: 1,
    openBalanceCents: 713_861n,
    updatedBalanceCents: 718_100n,
    nextDueDate: "2026-10-10",
    ...overrides,
  };
}

describe("centsToInput", () => {
  it("formata no padrão aceito por currencyToCents", () => {
    expect(centsToInput(123_456_78n)).toBe("123.456,78");
    expect(centsToInput(5n)).toBe("0,05");
  });
});

describe("todayIso", () => {
  it("usa a data local", () => {
    expect(todayIso(new Date(2026, 9, 17, 23, 30))).toBe("2026-10-17");
  });
});

describe("resolveStandaloneCharge", () => {
  it("monta o corpo da ação com multa, mora e carência", () => {
    const result = resolveStandaloneCharge({
      ...defaultStandaloneDraft(TODAY),
      counterpartyId: "counterparty-1",
      agreementId: "agreement-1",
      description: "  Multa de trânsito AIT 123  ",
      reference: "AIT 123",
      amount: "293,47",
      lateFee: "2",
      lateInterestMonthly: "1",
      graceDays: "5",
    });
    expect(result.payload).toEqual({
      counterpartyId: "counterparty-1",
      agreementId: "agreement-1",
      category: "TRAFFIC_FINE",
      description: "Multa de trânsito AIT 123",
      reference: "AIT 123",
      amountCents: "29347",
      dueDate: "2026-10-24",
      installmentCount: 1,
      frequency: "ONCE",
      lateFeeBasisPoints: 200,
      lateInterestMonthlyBasisPoints: 100,
      graceDays: 5,
      earlyPaymentDiscountBasisPoints: 0,
    });
    expect(result.schedule).toHaveLength(1);
  });

  it("parcela sem juros e põe o resto na primeira parcela", () => {
    const result = resolveStandaloneCharge({
      ...defaultStandaloneDraft(TODAY),
      counterpartyId: "counterparty-1",
      description: "Avaria no para-choque",
      category: "DAMAGE",
      amount: "1.000,00",
      installmentCount: "3",
      frequency: "WEEKLY",
    });
    expect(result.schedule.map((item) => item.amountCents)).toEqual([33_334n, 33_333n, 33_333n]);
    expect(result.schedule.map((item) => item.dueDate)).toEqual([
      "2026-10-24",
      "2026-10-31",
      "2026-11-07",
    ]);
    expect(result.payload.frequency).toBe("WEEKLY");
  });

  it("explica o que falta", () => {
    const base = defaultStandaloneDraft(TODAY);
    expect(() => resolveStandaloneCharge(base)).toThrow("Selecione o cliente");
    expect(() =>
      resolveStandaloneCharge({ ...base, counterpartyId: "c", description: "Multa" }),
    ).toThrow("Valor da cobrança: informe um valor");
    expect(() =>
      resolveStandaloneCharge({
        ...base,
        counterpartyId: "c",
        description: "Multa",
        amount: "abc",
      }),
    ).toThrow("valor monetário inválido");
    expect(() =>
      resolveStandaloneCharge({
        ...base,
        counterpartyId: "c",
        description: "Multa",
        amount: "10,00",
        lateFee: "200",
      }),
    ).toThrow("Multa: o máximo é 100%");
  });
});

describe("renegociação", () => {
  it("pré-preenche com o saldo atualizado e os termos do contrato", () => {
    const draft = defaultRenegotiationDraft(plan(), TODAY);
    expect(draft.principal).toBe("7.181,00");
    expect(draft.installmentCount).toBe("4");
    expect(draft.firstDueDate).toBe("2026-11-16");
    expect(draft.financingMonthlyRate).toBe("1,99");
    expect(draft.lateFee).toBe("2");
    expect(draft.graceDays).toBe("3");
  });

  it("gera a prévia pela Tabela Price e o corpo da ação", () => {
    const result = resolveRenegotiation(
      {
        ...defaultRenegotiationDraft(plan(), TODAY),
        principal: "10.000,00",
        installmentCount: "6",
        firstDueDate: "2026-11-10",
        reason: "Cliente pediu prazo maior",
      },
      TODAY,
    );
    expect(result.schedule.map((item) => item.amountCents)).toEqual([
      178_466n,
      178_466n,
      178_466n,
      178_466n,
      178_466n,
      178_463n,
    ]);
    expect(result.totalInterestCents).toBe(70_793n);
    expect(result.payload).toEqual({
      principalCents: "1000000",
      installmentCount: 6,
      firstDueDate: "2026-11-10",
      frequency: "MONTHLY",
      financingMonthlyRateBasisPoints: 199,
      amortizationMethod: "PRICE",
      lateFeeBasisPoints: 200,
      lateInterestMonthlyBasisPoints: 100,
      graceDays: 3,
      earlyPaymentDiscountBasisPoints: 0,
      reason: "Cliente pediu prazo maior",
    });
  });

  it("recusa vencimento no passado e juros com parcelas semanais", () => {
    const draft = defaultRenegotiationDraft(plan(), TODAY);
    expect(() => resolveRenegotiation({ ...draft, firstDueDate: "2026-10-01" }, TODAY)).toThrow(
      "passado",
    );
    expect(() => resolveRenegotiation({ ...draft, frequency: "WEEKLY" }, TODAY)).toThrow(
      "parcelas mensais",
    );
    expect(
      resolveRenegotiation({ ...draft, frequency: "WEEKLY", financingMonthlyRate: "0" }, TODAY)
        .payload.amortizationMethod,
    ).toBe("LINEAR");
  });
});
