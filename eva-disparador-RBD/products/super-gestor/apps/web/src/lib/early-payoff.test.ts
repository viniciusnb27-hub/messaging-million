import { readFileSync } from "node:fs";
import { buildInstallmentSchedule } from "@yatta/domain";
import { describe, expect, it } from "vitest";
import {
  calculateEarlyPayoff,
  daysBetween,
  presentValueCents,
  type EarlyPayoffInstallment,
  type EarlyPayoffMode,
  type InstallmentStatus,
} from "./early-payoff";
import golden from "./early-payoff.golden.json";

function scheduleFor(
  paid: Partial<Record<string, number>>,
  status: Partial<Record<string, string>>,
): EarlyPayoffInstallment[] {
  return golden.schedule.installments.map((item) => ({
    id: `inst-${item.sequence}`,
    sequence: item.sequence,
    dueDate: item.dueDate,
    amountCents: BigInt(item.amountCents),
    paidCents: BigInt(paid[String(item.sequence)] ?? 0),
    status: (status[String(item.sequence)] ?? "OPEN") as InstallmentStatus,
  }));
}

describe("presentValueCents", () => {
  it.each(golden.presentValue)(
    "VP de $balanceCents a $rateBasisPoints bp por $daysAhead dias",
    ({ balanceCents, rateBasisPoints, daysAhead, expectedCents }) => {
      expect(presentValueCents(BigInt(balanceCents), rateBasisPoints, daysAhead)).toBe(
        BigInt(expectedCents),
      );
    },
  );

  it("nunca devolve valor maior que o saldo nem negativo", () => {
    expect(presentValueCents(0n, 199, 30)).toBe(0n);
    expect(presentValueCents(-5n, 199, 30)).toBe(0n);
    expect(presentValueCents(5000n, 199, -10)).toBe(5000n);
  });

  it("rejeita taxa inválida", () => {
    expect(() => presentValueCents(100n, -1, 30)).toThrow("Taxa");
    expect(() => presentValueCents(100n, 1.5, 30)).toThrow("Taxa");
  });
});

describe("calculateEarlyPayoff", () => {
  it("usa o mesmo cronograma de buildInstallmentSchedule", () => {
    const schedule = buildInstallmentSchedule({
      principalCents: 1_000_000n,
      installmentCount: 6,
      firstDueDate: "2026-11-10",
      frequency: "MONTHLY",
      financingMonthlyRateBasisPoints: golden.schedule.monthlyRateBasisPoints,
      amortizationMethod: "PRICE",
    });
    expect(
      schedule.map((item) => ({
        sequence: item.sequence,
        dueDate: item.dueDate,
        amountCents: Number(item.amountCents),
      })),
    ).toEqual(golden.schedule.installments);
  });

  it.each(golden.quotes)("caso $code", (scenario) => {
    const quote = calculateEarlyPayoff({
      asOfDate: scenario.asOfDate,
      monthlyRateBasisPoints: golden.schedule.monthlyRateBasisPoints,
      installments: scheduleFor(scenario.paid, scenario.status),
      mode: scenario.mode as EarlyPayoffMode,
      installmentCount: scenario.installmentCount,
    });
    expect(quote.lines.map((line) => line.sequence)).toEqual(scenario.expected.sequences);
    expect(quote.lines.map((line) => Number(line.presentValueCents))).toEqual(
      scenario.expected.presentValues,
    );
    expect(quote.nominalCents).toBe(BigInt(scenario.expected.nominalCents));
    expect(quote.presentValueCents).toBe(BigInt(scenario.expected.presentValueCents));
    expect(quote.discountCents).toBe(BigInt(scenario.expected.discountCents));
    expect(quote.overdue.map((line) => line.sequence)).toEqual(scenario.expected.overdueSequences);
    expect(quote.remainingFutureInstallments).toBe(scenario.expected.remainingFutureInstallments);
    for (const line of quote.lines) {
      expect(line.discountCents).toBe(line.balanceCents - line.presentValueCents);
      expect(line.presentValueCents <= line.balanceCents).toBe(true);
    }
  });

  it("quitação no vencimento anterior fica próxima do saldo devedor da Tabela Price", () => {
    // Saldo após a 3ª parcela = 514.773 centavos; a diferença vem de meses com 28/31 dias.
    const scenario = golden.quotes.find((item) => item.code === "TOTAL_ON_DUE_DATE_OF_THIRD");
    expect(scenario).toBeDefined();
    const difference = Math.abs(514_773 - (scenario?.expected.presentValueCents ?? 0));
    expect(difference).toBeLessThan(50);
  });

  it("taxa zero não dá desconto", () => {
    const quote = calculateEarlyPayoff({
      asOfDate: "2026-10-17",
      monthlyRateBasisPoints: 0,
      installments: scheduleFor({}, {}),
      mode: "TOTAL",
    });
    expect(quote.discountCents).toBe(0n);
    expect(quote.presentValueCents).toBe(quote.nominalCents);
  });

  it("ignora parcelas pagas, canceladas e renegociadas", () => {
    const quote = calculateEarlyPayoff({
      asOfDate: "2026-10-17",
      monthlyRateBasisPoints: 199,
      installments: scheduleFor(
        { "1": 178_466 },
        { "1": "PAID", "2": "CANCELLED", "3": "RENEGOTIATED" },
      ),
      mode: "TOTAL",
    });
    expect(quote.lines.map((line) => line.sequence)).toEqual([4, 5, 6]);
  });

  it("valida N em LAST_N e exige parcelas futuras", () => {
    const installments = scheduleFor({}, {});
    expect(() =>
      calculateEarlyPayoff({
        asOfDate: "2026-10-17",
        monthlyRateBasisPoints: 199,
        installments,
        mode: "LAST_N",
        installmentCount: 7,
      }),
    ).toThrow("de 1 a 6");
    expect(() =>
      calculateEarlyPayoff({
        asOfDate: "2026-10-17",
        monthlyRateBasisPoints: 199,
        installments,
        mode: "LAST_N",
      }),
    ).toThrow("de 1 a 6");
    expect(() =>
      calculateEarlyPayoff({
        asOfDate: "2027-05-01",
        monthlyRateBasisPoints: 199,
        installments,
        mode: "TOTAL",
      }),
    ).toThrow("Não há parcelas a vencer");
    expect(() =>
      calculateEarlyPayoff({
        asOfDate: "2026-02-30",
        monthlyRateBasisPoints: 199,
        installments,
        mode: "TOTAL",
      }),
    ).toThrow("data inválida");
  });

  it("conta dias corridos como o Postgres", () => {
    expect(daysBetween("2026-10-17", "2026-11-10")).toBe(24);
    expect(daysBetween("2027-02-10", "2027-03-10")).toBe(28);
    expect(daysBetween("2026-03-01", "2026-03-29")).toBe(28);
  });
});

describe("paridade com o pgTAP", () => {
  // O teste SQL repete os mesmos números; este guarda impede que um lado mude sozinho.
  const sql = readFileSync(
    new URL(
      "../../../../supabase/tests/database/011_receivable_operations.test.sql",
      import.meta.url,
    ),
    "utf8",
  );

  it.each(golden.presentValue)(
    "pgTAP confere VP($balanceCents, $rateBasisPoints, $daysAhead) = $expectedCents",
    ({ balanceCents, rateBasisPoints, daysAhead, expectedCents }) => {
      expect(sql).toContain(
        `app.early_payoff_present_value_cents(${balanceCents}, ${rateBasisPoints}, ${daysAhead}), ${expectedCents}::bigint`,
      );
    },
  );

  it.each(golden.quotes)("pgTAP confere o total do caso $code", (scenario) => {
    expect(sql).toContain(`'${scenario.code}'`);
    expect(sql).toContain(`${scenario.expected.presentValueCents}::bigint`);
    expect(sql).toContain(`${scenario.expected.discountCents}::bigint`);
  });
});
