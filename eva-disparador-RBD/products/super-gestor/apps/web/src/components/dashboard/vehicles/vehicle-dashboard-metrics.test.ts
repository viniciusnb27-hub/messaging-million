import { describe, expect, it } from "vitest";
import { buildMockVehicleDashboard } from "./vehicle-dashboard-mock";
import { compactMoney, dueLabel } from "./format";
import { mapAgingRows, mapOverdueCustomerRow } from "./use-vehicle-dashboard";
import {
  AGING_BUCKETS,
  addDays,
  agingBars,
  agingBucketFor,
  customerLink,
  daysBetween,
  fleetOccupancyBasisPoints,
  formatBasisPointsPercent,
  formatMonthlyRate,
  overdueCustomers,
  ratioBasisPoints,
  splitOpenBalance,
  summarizeAging,
  summarizeOverdueWeeklyRentals,
  summarizePortfolio,
  summarizeSales,
  todayIn,
  upcomingDue,
  type OpenVehicleInstallment,
} from "./vehicle-dashboard-metrics";

const TODAY = "2026-10-17";

function installment(
  overrides: Partial<OpenVehicleInstallment> & { id: string; dueOffset: number },
): OpenVehicleInstallment {
  const { dueOffset, ...rest } = overrides;
  return {
    scheduleType: "VEHICLE_SALE",
    frequency: "MONTHLY",
    agreementId: "ag-1",
    agreementNumber: "VDA-1",
    counterpartyId: "cp-1",
    customerAccountId: null,
    customer: "Comprador Parcelado",
    asset: "Onix",
    sequence: 1,
    installmentCount: 4,
    originalCents: 1_100_000n,
    paidCents: 0n,
    interestCents: 100_000n,
    ...rest,
    dueDate: addDays(TODAY, dueOffset),
  };
}

/** Mesmo cenário do pgTAP supabase/tests/016_vehicle_dashboard_views.test.sql. */
const scenario: OpenVehicleInstallment[] = [
  installment({ id: "402", dueOffset: -120, sequence: 2 }),
  installment({ id: "403", dueOffset: -45, sequence: 3 }),
  installment({ id: "404", dueOffset: 3, sequence: 4, paidCents: 150_000n }),
  installment({ id: "405", dueOffset: 30, sequence: 5, interestCents: 80_000n }),
  ...[
    { id: "411", dueOffset: -75, paidCents: 20_000n },
    { id: "412", dueOffset: -20, paidCents: 0n },
    { id: "413", dueOffset: -5, paidCents: 0n },
    { id: "414", dueOffset: 0, paidCents: 0n },
    { id: "415", dueOffset: 7, paidCents: 0n },
  ].map((row, index) =>
    installment({
      ...row,
      scheduleType: "VEHICLE_RENT",
      frequency: "WEEKLY",
      agreementId: "ag-2",
      agreementNumber: "LOC-1",
      counterpartyId: "cp-2",
      customer: "Motorista Semanal",
      installmentCount: null,
      sequence: index + 1,
      originalCents: 60_000n,
      interestCents: 0n,
    }),
  ),
];

describe("faixas de inadimplência", () => {
  it.each([
    [-3, null],
    [0, null],
    [1, "1-15"],
    [15, "1-15"],
    [16, "16-30"],
    [30, "16-30"],
    [31, "31-60"],
    [60, "31-60"],
    [61, "61-90"],
    [90, "61-90"],
    [91, "90+"],
    [400, "90+"],
  ])("%i dias de atraso -> %s", (days, bucket) => {
    expect(agingBucketFor(days)).toBe(bucket);
  });

  it("ignora valores inválidos", () => {
    expect(agingBucketFor(Number.NaN)).toBeNull();
  });

  it("as faixas cobrem todos os dias sem buracos nem sobreposição", () => {
    for (let index = 1; index < AGING_BUCKETS.length; index += 1) {
      expect(AGING_BUCKETS[index]?.minDays).toBe((AGING_BUCKETS[index - 1]?.maxDays ?? 0) + 1);
    }
    expect(AGING_BUCKETS.at(-1)?.maxDays).toBeNull();
  });

  it("agrupa o cenário do pgTAP por faixa em valor e quantidade", () => {
    const aging = summarizeAging(scenario, TODAY);
    expect(
      aging.map((row) => [row.code, row.installments, row.balanceCents, row.saleBalanceCents]),
    ).toEqual([
      ["1-15", 1, 60_000n, 0n],
      ["16-30", 1, 60_000n, 0n],
      ["31-60", 1, 1_100_000n, 1_100_000n],
      ["61-90", 1, 40_000n, 0n],
      ["90+", 1, 1_100_000n, 1_100_000n],
    ]);
  });

  it("conta clientes distintos por faixa", () => {
    const aging = summarizeAging(
      [
        installment({ id: "a", dueOffset: -3, counterpartyId: "x" }),
        installment({ id: "b", dueOffset: -4, counterpartyId: "x" }),
        installment({ id: "c", dueOffset: -5, counterpartyId: "y" }),
      ],
      TODAY,
    );
    expect(aging[0]).toMatchObject({ installments: 3, customers: 2 });
  });

  it("barras são relativas à maior faixa e mostram a participação no vencido", () => {
    const bars = agingBars(summarizeAging(scenario, TODAY));
    expect(bars.map((bar) => bar.widthPercent)).toEqual([5.45, 5.45, 100, 3.63, 100]);
    expect(bars.map((bar) => bar.shareBasisPoints)).toEqual([254, 254, 4661, 169, 4661]);
  });

  it("barras vazias quando não há atraso", () => {
    const bars = agingBars(summarizeAging([], TODAY));
    expect(bars.every((bar) => bar.widthPercent === 0 && bar.shareBasisPoints === 0)).toBe(true);
  });
});

describe("ocupação da frota", () => {
  it("alugados sobre a frota operacional (com manutenção e reservados)", () => {
    expect(
      fleetOccupancyBasisPoints({ rented: 1, available: 1, reserved: 0, maintenance: 1 }),
    ).toBe(3333);
    expect(
      fleetOccupancyBasisPoints({ rented: 26, available: 2, reserved: 0, maintenance: 2 }),
    ).toBe(8667);
    expect(
      fleetOccupancyBasisPoints({ rented: 27, available: 0, reserved: 1, maintenance: 2 }),
    ).toBe(9000);
  });

  it("frota vazia tem ocupação zero e frota toda alugada tem 100%", () => {
    expect(
      fleetOccupancyBasisPoints({ rented: 0, available: 0, reserved: 0, maintenance: 0 }),
    ).toBe(0);
    expect(
      fleetOccupancyBasisPoints({ rented: 30, available: 0, reserved: 0, maintenance: 0 }),
    ).toBe(10_000);
  });

  it("arredonda meio para cima como o round do Postgres", () => {
    expect(ratioBasisPoints(1n, 8n)).toBe(1250);
    expect(ratioBasisPoints(1n, 16n)).toBe(625);
    expect(ratioBasisPoints(1n, 32n)).toBe(313);
    expect(ratioBasisPoints(2n, 3n)).toBe(6667);
  });

  it("formata pontos-base em porcentagem", () => {
    expect(formatBasisPointsPercent(3333)).toBe("33,3%");
    expect(formatBasisPointsPercent(10_000)).toBe("100%");
    expect(formatMonthlyRate(199)).toBe("1,99% a.m.");
    expect(formatMonthlyRate(null)).toBe("—");
  });
});

describe("carteira, vencimentos e atrasos", () => {
  it("pagamento parcial abate juros antes do principal", () => {
    expect(
      splitOpenBalance({ originalCents: 1_100_000n, paidCents: 150_000n, interestCents: 100_000n }),
    ).toEqual({ balanceCents: 950_000n, principalCents: 950_000n, interestCents: 0n });
    expect(
      splitOpenBalance({ originalCents: 1_100_000n, paidCents: 40_000n, interestCents: 100_000n }),
    ).toEqual({ balanceCents: 1_060_000n, principalCents: 1_000_000n, interestCents: 60_000n });
    expect(splitOpenBalance({ originalCents: 100n, paidCents: 120n, interestCents: 10n })).toEqual({
      balanceCents: 0n,
      principalCents: 0n,
      interestCents: 0n,
    });
  });

  it("resume a carteira como a view app_vehicle_dashboard_portfolio", () => {
    expect(summarizePortfolio(scenario, TODAY, { cents: 100_000n, payments: 1 })).toEqual({
      saleToMatureInstallments: 2,
      saleToMatureBalanceCents: 2_050_000n,
      saleToMaturePrincipalCents: 1_970_000n,
      saleToMatureInterestCents: 80_000n,
      saleOpenContracts: 1,
      rentToMatureBalanceCents: 120_000n,
      overdueInstallments: 5,
      overdueBalanceCents: 2_360_000n,
      openBalanceCents: 4_530_000n,
      receivedMonthCents: 100_000n,
      receivedMonthPayments: 1,
    });
  });

  it("próximos 7 dias vão de hoje até hoje + 6", () => {
    expect(upcomingDue(scenario, TODAY).map((row) => [row.id, row.daysUntilDue])).toEqual([
      ["414", 0],
      ["404", 3],
    ]);
  });

  it("aluguéis semanais em atraso", () => {
    expect(summarizeOverdueWeeklyRentals(scenario, TODAY)).toEqual({
      overdueContracts: 1,
      overdueDrivers: 1,
      overdueInstallments: 3,
      overdueBalanceCents: 160_000n,
      maxDaysLate: 75,
    });
  });

  it("maiores atrasos por cliente, do mais antigo para o mais recente", () => {
    const rows = overdueCustomers(scenario, TODAY);
    expect(
      rows.map((row) => [
        row.counterpartyId,
        row.overdueInstallments,
        row.overdueBalanceCents,
        row.maxDaysLate,
        row.agingBucket,
      ]),
    ).toEqual([
      ["cp-1", 2, 2_200_000n, 120, "90+"],
      ["cp-2", 3, 160_000n, 75, "61-90"],
    ]);
    expect(rows[0]?.oldestDueDate).toBe(addDays(TODAY, -120));
  });

  it("link do cliente usa o Customer 360 quando há conta vinculada", () => {
    expect(customerLink("abc-1")).toBe("/clientes/abc-1");
    expect(customerLink(null)).toBe("/clientes");
  });
});

describe("vendas do mês", () => {
  it("separa à vista e parceladas, com ticket e taxas médias", () => {
    const summary = summarizeSales([
      {
        mode: "INSTALLMENT",
        priceCents: 5_000_000n,
        downPaymentCents: 1_000_000n,
        financedPrincipalCents: 4_000_000n,
        monthlyRateBasisPoints: 199,
      },
      {
        mode: "INSTALLMENT",
        priceCents: 3_000_000n,
        downPaymentCents: 0n,
        financedPrincipalCents: 2_000_000n,
        monthlyRateBasisPoints: 250,
      },
      {
        mode: "CASH",
        priceCents: 3_000_000n,
        downPaymentCents: 0n,
        financedPrincipalCents: 0n,
        monthlyRateBasisPoints: 0,
      },
    ]);
    expect(summary).toMatchObject({
      salesCount: 3,
      salesTotalCents: 11_000_000n,
      cashSalesCount: 1,
      installmentSalesCount: 2,
      financedPrincipalCents: 6_000_000n,
      averageTicketCents: 3_666_667n,
      averageMonthlyRateBasisPoints: 224.5,
      weightedMonthlyRateBasisPoints: 216,
    });
  });

  it("sem vendas não divide por zero", () => {
    expect(summarizeSales([])).toMatchObject({
      salesCount: 0,
      averageTicketCents: 0n,
      averageMonthlyRateBasisPoints: null,
      weightedMonthlyRateBasisPoints: null,
    });
  });
});

describe("datas e formatação", () => {
  it("conta dias corridos sem depender do fuso local", () => {
    expect(daysBetween("2026-10-17", "2026-10-24")).toBe(7);
    expect(daysBetween("2026-03-01", "2026-02-27")).toBe(-2);
    expect(addDays("2026-12-30", 3)).toBe("2027-01-02");
  });

  it("hoje no fuso de São Paulo", () => {
    expect(todayIn("America/Sao_Paulo", new Date("2026-10-18T01:30:00Z"))).toBe("2026-10-17");
  });

  it("valores compactos e rótulos de vencimento", () => {
    expect(compactMoney(124_000_000n)).toBe("R$ 1,24 mi");
    expect(compactMoney(8_640_000n)).toBe("R$ 86,4 mil");
    expect(compactMoney(95_000n)).toBe("R$ 950,00");
    expect(dueLabel(0)).toBe("Hoje");
    expect(dueLabel(1)).toBe("Amanhã");
    expect(dueLabel(5)).toBe("Em 5 dias");
  });
});

describe("mapeamento das views e modo demonstração", () => {
  it("preenche faixas ausentes com zero e lê bigint como texto ou número", () => {
    const aging = mapAgingRows([
      {
        bucket: "31-60",
        installments: 2,
        customers: 1,
        balance_cents: "2200000",
        sale_balance_cents: 2200000,
        rent_balance_cents: 0,
      },
    ]);
    expect(aging.map((row) => row.balanceCents)).toEqual([0n, 0n, 2_200_000n, 0n, 0n]);
    expect(
      mapOverdueCustomerRow({ counterparty_id: "c", aging_bucket: "bogus", max_days_late: "12" }),
    ).toMatchObject({ agingBucket: null, maxDaysLate: 12, customer: "Cliente" });
  });

  it("gera dados no porte da Celomar coerentes entre si", () => {
    const data = buildMockVehicleDashboard(TODAY);
    expect(data.portfolio.saleOpenContracts).toBe(150);
    expect(data.fleet.fleetTotal).toBe(30);
    expect(data.aging.reduce((sum, row) => sum + row.balanceCents, 0n)).toBe(
      data.portfolio.overdueBalanceCents,
    );
    expect(data.upcoming.every((row) => row.daysUntilDue >= 0 && row.daysUntilDue < 7)).toBe(true);
    expect(data.topOverdue.length).toBeGreaterThan(0);
    expect(buildMockVehicleDashboard(TODAY)).toEqual(data);
  });
});
