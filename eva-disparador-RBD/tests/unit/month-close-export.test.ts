import { describe, expect, it } from "vitest";
import {
  buildMonthCloseCsv,
  centsToDecimal,
  dreRows,
  monthCloseFileName,
  monthLabel,
  type MonthCloseReport,
} from "@/lib/eva/finance/month-close-export";

const report: MonthCloseReport = {
  periodMonth: "2026-09-01",
  periodEnd: "2026-09-30",
  monthEnded: true,
  dre: {
    grossRevenueCents: 7980,
    reversalsCents: 0,
    taxCents: 1236,
    netRevenueCents: 6744,
    providerFeesCents: 398,
    lsxCostCents: 2070,
    marginCents: 4276,
    franchiseShareCents: 805,
    resultCents: 3471,
  },
  counts: { payments: 2, reversals: 0, coveredLives: 3 },
  byKind: { MENSALIDADE: { count: 2, grossCents: 7980 } },
  references: { lsxCostPerLifeCents: 690, lsxVersion: "lsx-v1" },
  franchise: {
    totals: { receivedCents: 7980, shareCents: 805, excludedShareCents: 805 },
    units: [
      {
        businessUnitId: "u1",
        code: "REV",
        name: "Revenda; Centro",
        totals: { receivedCents: 7980, shareCents: 805 },
      },
    ],
  },
  ledgerDre: null,
  ledgerDifferenceCents: null,
  lines: [
    {
      paymentId: "p1",
      paidOn: "2026-09-10",
      provider: "asaas",
      contractId: "c1",
      contractNumber: "N4-1",
      kind: "MENSALIDADE",
      grossCents: 3990,
      taxCents: 618,
      feeCents: 199,
      netCents: 3173,
    },
  ],
  closed: null,
  closeEnabled: false,
  externalEffects: false,
};

describe("fechamento do mês", () => {
  it("formata mês e valores em português", () => {
    expect(monthLabel("2026-09-01")).toBe("setembro de 2026");
    expect(centsToDecimal(123456)).toBe("1.234,56");
    expect(monthCloseFileName(report, "csv")).toBe("fechamento-2026-09.csv");
  });

  it("a DRE simples fecha no resultado", () => {
    const rows = dreRows(report);
    expect(rows.at(-1)).toEqual({ label: "Resultado do mês", cents: 3471, total: true });
    expect(rows.find((r) => r.label.includes("Repasse"))?.cents).toBe(-805);
  });

  it("gera a planilha do contador com BOM, ponto e vírgula e uma linha por pagamento", () => {
    const csv = buildMonthCloseCsv(report);
    expect(csv.charCodeAt(0) === 0xfeff).toBe(true);
    expect(csv).toContain("Fechamento de setembro de 2026");
    expect(csv).toContain("Prévia (mês ainda não fechado)");
    expect(csv).toContain("Receita bruta (pagamentos confirmados);79,80");
    expect(csv).toContain("Resultado do mês;34,71");
    expect(csv).toContain('"Revenda; Centro";79,80;8,05');
    expect(csv).toContain("10/09/2026;N4-1;Mensalidade;39,90;6,18;1,99;31,73;p1");
  });
});
