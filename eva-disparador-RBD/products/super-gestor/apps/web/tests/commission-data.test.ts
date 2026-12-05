import { describe, expect, it, vi } from "vitest";

vi.mock("../src/lib/supabase", () => ({ supabase: { from: vi.fn(), rpc: vi.fn() } }));

const {
  buildSaveRuleInput,
  chargeLabel,
  defaultPeriod,
  emptyRuleForm,
  formatCents,
  lineSummary,
  mapCommissionContext,
  mapCommissionEntryRow,
  mapSellerReport,
  missingFieldLabel,
  paidAtInput,
  parseMoneyToCents,
  parsePercentToBasisPoints,
  reversalText,
  roleLabel,
  scopeDescription,
  toCommissionError,
  validatePeriod,
  validateRuleForm,
} = await import("../src/lib/commission-data");

// Regras de comissão: todos os valores são fictícios (o cliente não respondeu).
describe("commission-data", () => {
  it("lê percentual e valor em reais como o financeiro digita", () => {
    expect(parsePercentToBasisPoints("10")).toBe(1000);
    expect(parsePercentToBasisPoints("7,5")).toBe(750);
    expect(parsePercentToBasisPoints("2.25%")).toBe(225);
    expect(parsePercentToBasisPoints("101")).toBeNull();
    expect(parsePercentToBasisPoints("abc")).toBeNull();
    expect(parseMoneyToCents("20")).toBe(2000);
    expect(parseMoneyToCents("R$ 1.234,56")).toBe(123456);
    expect(parseMoneyToCents("-5")).toBeNull();
  });

  it("valida a regra antes de enviar", () => {
    const form = emptyRuleForm("FUNERAL", "2026-10-18");
    expect(validateRuleForm(form).sellerValue).toBe("Informe o percentual (0 a 100).");

    form.seller = { type: "PERCENTAGE", value: "10", base: "BOTH", monthlyCount: "" };
    expect(validateRuleForm(form)).toEqual({
      sellerMonthlyCount: "Informe quantas mensalidades pagam comissão (1 a 600).",
    });

    form.seller.monthlyCount = "3";
    form.cancelDays = "noventa";
    expect(validateRuleForm(form)).toHaveProperty("cancelDays");
    form.cancelDays = "90";
    form.supervisorEnabled = true;
    expect(validateRuleForm(form)).toHaveProperty("supervisorValue");
    form.supervisor = { type: "FIXED", value: "5,00", base: "ADHESION", monthlyCount: "" };
    expect(validateRuleForm(form)).toEqual({});
  });

  it("monta o input do comando da regra", () => {
    const form = emptyRuleForm("TELEMEDICINE", "2026-10-18");
    form.seller = { type: "FIXED", value: "20,00", base: "MONTHLY", monthlyCount: "12" };
    form.eligibilityDays = "7";
    form.cancelDays = "30";
    expect(buildSaveRuleInput("luto-cruzeiro", form)).toEqual({
      tenantSlug: "luto-cruzeiro",
      productCode: "TELEMEDICINE",
      type: "FIXED",
      basisPoints: null,
      fixedCents: 2000,
      base: "MONTHLY",
      monthlyInstallmentsCount: 12,
      eligibilityDays: 7,
      supervisor: null,
      reversal: { onCancellationWithinDays: 30, onDelinquencyWithinDays: null },
      effectiveFrom: "2026-10-18",
    });
  });

  it("lê o contexto do banco e descreve a regra em português", () => {
    const context = mapCommissionContext({
      organizationId: "org-1",
      planTenant: true,
      scope: "TEAM",
      canManage: false,
      currentSellerId: "seller-1",
      today: "2026-10-18",
      products: [
        {
          productCode: "FUNERAL",
          configured: true,
          config: {
            source: "PLAN_RULES",
            version: 3,
            effectiveFrom: "2026-10-01",
            eligibilityDays: 0,
            seller: {
              type: "PERCENTAGE",
              basisPoints: 1000,
              base: "BOTH",
              monthlyInstallmentsCount: 3,
            },
            supervisor: { type: "FIXED", fixedCents: 500, base: "ADHESION" },
            reversal: { onCancellationWithinDays: 90, onDelinquencyWithinDays: null },
          },
          missing: [],
        },
        {
          productCode: "TELEMEDICINE",
          configured: false,
          config: null,
          missing: ["commission.byProduct.TELEMEDICINE.type", "commission.effectiveFrom"],
          legacyFirstPaymentRule: false,
        },
        { productCode: "VEICULO", configured: true },
      ],
    });
    expect(context.scope).toBe("TEAM");
    expect(context.products).toHaveLength(2);
    const funeral = context.products[0]?.config;
    expect(funeral && lineSummary(funeral.seller)).toBe(
      "10% do valor de cada parcela da adesão e de cada uma das 3 primeiras mensalidades",
    );
    expect(funeral?.supervisor && lineSummary(funeral.supervisor)).toBe(
      "R$ 5,00 por pagamento de cada parcela da adesão",
    );
    expect(funeral && reversalText(funeral)).toBe(
      "Estorna se o cliente cancelar em até 90 dias depois da ativação.",
    );
    expect(context.products[1]?.missing.map(missingFieldLabel)).toEqual([
      "tipo (percentual ou valor fixo)",
      "a partir de quando a regra vale",
    ]);
    expect(scopeDescription("OWN")).toBe("Você vê só as suas comissões.");
    expect(mapCommissionContext({ scope: "QUALQUER" }).scope).toBe("NONE");
  });

  it("mostra a linha de comissão e o relatório com centavos exatos", () => {
    const row = mapCommissionEntryRow({
      id: "e1",
      seller_id: "s2",
      seller_name: "Supervisora Exemplo",
      beneficiary_role: "SUPERVISOR",
      origin_seller_name: "Vendedor Exemplo",
      product_code: "FUNERAL",
      order_number: "PED-000001",
      charge_kind: "ADHESION",
      installment_number: 2,
      amount_cents: "-500",
      status: "ELIGIBLE",
      reversal_of_id: "e0",
      batch_number: null,
    });
    expect(row.amountCents).toBe(-500n);
    expect(row.isClawback).toBe(true);
    expect(formatCents(row.amountCents)).toBe("-R$ 5,00");
    expect(chargeLabel(row)).toBe("Adesão · parcela 2");
    expect(roleLabel(row)).toBe("Supervisor (venda de Vendedor Exemplo)");
    expect(chargeLabel({ chargeKind: null, installmentNumber: null })).toBe("1º pagamento");

    const report = mapSellerReport({
      scope: "ALL",
      sellers: [
        {
          sellerId: "s1",
          sellerName: "Vendedor Exemplo",
          teamRole: "SELLER",
          entries: 3,
          netCents: "1100",
        },
      ],
      totals: { entries: 3, netCents: "1100", paidCents: "0" },
    });
    expect(report.sellers[0]).toMatchObject({
      teamRole: "Vendedor",
      netCents: 1100n,
      clawbackCents: 0n,
    });
    expect(report.totals.netCents).toBe(1100n);
  });

  it("período padrão, validação e data do pagamento do lote", () => {
    expect(defaultPeriod("2026-10-18")).toEqual({
      periodStart: "2026-10-01",
      periodEnd: "2026-10-18",
    });
    expect(validatePeriod("2026-10-10", "2026-10-01")).toBe("O fim do período é antes do início.");
    expect(validatePeriod("2026-10-01", "2026-10-19", "2026-10-18")).toBe(
      "O fim do período não pode ser depois de hoje.",
    );
    expect(validatePeriod("2026-10-01", "2026-10-18", "2026-10-18")).toBeNull();
    expect(paidAtInput("2026-10-18", "2026-10-18")).toBeUndefined();
    expect(paidAtInput("2026-10-15", "2026-10-18")).toBe("2026-10-15T12:00:00-03:00");
  });

  it("traduz o erro do banco", () => {
    expect(toCommissionError({ code: "42501", message: "" }, "x").message).toBe(
      "Só o financeiro ou o administrador pode fazer isso nas comissões.",
    );
    expect(toCommissionError({ code: "PGRST202", message: "not found" }, "x").message).toBe(
      "O fechamento de comissões ainda não foi instalado neste banco.",
    );
    expect(
      toCommissionError({ code: "P0002", message: "Nenhuma comissão elegível" }, "x").message,
    ).toBe("Nenhuma comissão elegível");
  });
});
