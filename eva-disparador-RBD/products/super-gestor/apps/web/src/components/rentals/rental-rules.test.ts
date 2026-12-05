import { describe, expect, it } from "vitest";
import {
  addDays,
  allowancePeriods,
  buildFinalSettlement,
  calculateExcessMileage,
  daysBetween,
  defaultDriverShareBasisPoints,
  drivenKm,
  fuelShortfallCents,
  isFutureRentPeriod,
  rentalBlockDecision,
  splitDeposit,
  trafficFineChargeCents,
  weeklyPeriod,
  weeklyPeriodsToGenerate,
  type SettlementOpenItem,
} from "./rental-rules";

// Mesmo cenário do pgTAP 005_vehicle_rental_operations.test.sql:
// contrato começa na segunda 05/10/2026, vence toda segunda.
const calendar = { startsAt: "2026-10-05", firstDueDate: "2026-10-05", endsAt: null };

describe("calendário semanal", () => {
  it("calcula início, fim e vencimento de cada semana", () => {
    expect(weeklyPeriod(calendar, 1)).toEqual({
      index: 1,
      periodStart: "2026-10-05",
      periodEnd: "2026-10-11",
      dueDate: "2026-10-05",
    });
    expect(weeklyPeriod(calendar, 4)).toEqual({
      index: 4,
      periodStart: "2026-10-26",
      periodEnd: "2026-11-01",
      dueDate: "2026-10-26",
    });
  });

  it("mantém o dia da semana do primeiro vencimento mesmo atravessando mês e ano", () => {
    const sexta = { startsAt: "2026-12-14", firstDueDate: "2026-12-18", endsAt: null };
    const periods = [1, 2, 3, 4].map((index) => weeklyPeriod(sexta, index).dueDate);
    expect(periods).toEqual(["2026-12-18", "2026-12-25", "2027-01-01", "2027-01-08"]);
    for (const due of periods) expect(new Date(`${due}T00:00:00Z`).getUTCDay()).toBe(5);
  });

  it("gera sempre N semanas à frente para contrato sem data de fim", () => {
    const first = weeklyPeriodsToGenerate({
      ...calendar,
      asOf: "2026-10-07",
      weeksAhead: 4,
      lastGeneratedIndex: 0,
    });
    // horizonte 04/11: vencimentos 05/10, 12/10, 19/10, 26/10 e 02/11
    expect(first.map((period) => period.dueDate)).toEqual([
      "2026-10-05",
      "2026-10-12",
      "2026-10-19",
      "2026-10-26",
      "2026-11-02",
    ]);

    // Execução repetida no mesmo dia não gera nada (idempotente).
    expect(
      weeklyPeriodsToGenerate({
        ...calendar,
        asOf: "2026-10-07",
        weeksAhead: 4,
        lastGeneratedIndex: 5,
      }),
    ).toEqual([]);

    // Uma semana depois, abre exatamente mais uma semana.
    const next = weeklyPeriodsToGenerate({
      ...calendar,
      asOf: "2026-10-14",
      weeksAhead: 4,
      lastGeneratedIndex: 5,
    });
    expect(next.map((period) => period.index)).toEqual([6]);
    expect(next[0]?.dueDate).toBe("2026-11-09");
  });

  it("continua gerando por um ano inteiro sem data de fim", () => {
    let last = 0;
    let asOf = "2026-10-05";
    for (let week = 0; week < 52; week += 1) {
      last += weeklyPeriodsToGenerate({
        ...calendar,
        asOf,
        weeksAhead: 3,
        lastGeneratedIndex: last,
      }).length;
      asOf = addDays(asOf, 7);
    }
    // 52 execuções semanais mantêm 3 semanas à frente: 52 + 3 semanas geradas.
    expect(last).toBe(55);
  });

  it("para na semana que começa depois da data de fim (semana iniciada é devida)", () => {
    const periods = weeklyPeriodsToGenerate({
      ...calendar,
      endsAt: "2026-10-20",
      asOf: "2026-10-05",
      weeksAhead: 12,
      lastGeneratedIndex: 0,
    });
    expect(periods.map((period) => period.periodStart)).toEqual([
      "2026-10-05",
      "2026-10-12",
      "2026-10-19",
    ]);
  });

  it("recupera semanas atrasadas de contrato ativado depois do início", () => {
    const periods = weeklyPeriodsToGenerate({
      ...calendar,
      asOf: "2026-11-30",
      weeksAhead: 1,
      lastGeneratedIndex: 1,
    });
    expect(periods[0]?.index).toBe(2);
    expect(periods.at(-1)?.dueDate).toBe("2026-12-07");
  });

  it("valida semanas à frente", () => {
    expect(() =>
      weeklyPeriodsToGenerate({
        ...calendar,
        asOf: "2026-10-05",
        weeksAhead: 0,
        lastGeneratedIndex: 0,
      }),
    ).toThrow();
    expect(() =>
      weeklyPeriodsToGenerate({
        ...calendar,
        asOf: "2026-10-05",
        weeksAhead: 13,
        lastGeneratedIndex: 0,
      }),
    ).toThrow();
  });

  it("rejeita datas impossíveis", () => {
    expect(() => addDays("2026-02-30", 1)).toThrow();
    expect(daysBetween("2026-10-05", "2026-10-20")).toBe(15);
  });
});

describe("excedente de quilometragem", () => {
  it("soma só leituras consecutivas do mesmo veículo", () => {
    expect(
      drivenKm([
        { assetId: "kwid", mileage: 40000 },
        { assetId: "kwid", mileage: 41500 },
        { assetId: "kwid", mileage: 42000 }, // saída na troca
        { assetId: "hb20", mileage: 10000 }, // entrada do novo carro
        { assetId: "hb20", mileage: 10800 },
      ]),
    ).toBe(2800);
  });

  it("não aceita hodômetro voltando", () => {
    expect(() =>
      drivenKm([
        { assetId: "kwid", mileage: 41000 },
        { assetId: "kwid", mileage: 40000 },
      ]),
    ).toThrow();
  });

  it("conta semana iniciada inteira na franquia, mínimo uma", () => {
    expect(allowancePeriods(0)).toBe(1);
    expect(allowancePeriods(7)).toBe(1);
    expect(allowancePeriods(8)).toBe(2);
    expect(allowancePeriods(9)).toBe(2);
    expect(allowancePeriods(15)).toBe(3);
  });

  it("cobra o excedente por período (cenário do pgTAP)", () => {
    const base = { limitPerPeriod: 1000, centsPerKm: 50n };
    // 1.500 km na primeira semana com franquia de 1.000 km/semana a R$ 0,50/km.
    const week = calculateExcessMileage({
      ...base,
      drivenKm: 1500,
      daysSinceFirstReading: 7,
      alreadyBilledKm: 0,
    });
    expect(week).toEqual({ periods: 1, allowanceKm: 1000, excessKm: 500, amountCents: 25000n });
    // devolução no dia 16 com 2.000 km no total: 3 semanas de franquia, nada a mais a cobrar.
    expect(
      calculateExcessMileage({
        ...base,
        drivenKm: 2000,
        daysSinceFirstReading: 16,
        alreadyBilledKm: 500,
      }),
    ).toEqual({ periods: 3, allowanceKm: 3000, excessKm: 0, amountCents: 0n });
  });

  it("leituras repetidas na mesma semana não escondem nem duplicam o excedente", () => {
    // 400 + 400 + 600 km na mesma semana: 1.400 km para 1.000 de franquia.
    let billed = 0;
    let total = 0n;
    for (const [driven, days] of [
      [400, 2],
      [800, 4],
      [1400, 6],
    ] as const) {
      const result = calculateExcessMileage({
        drivenKm: driven,
        daysSinceFirstReading: days,
        alreadyBilledKm: billed,
        limitPerPeriod: 1000,
        centsPerKm: 50n,
      });
      billed += result.excessKm;
      total += result.amountCents;
    }
    expect(billed).toBe(400);
    expect(total).toBe(20000n);
  });

  it("franquia não usada numa semana compensa a seguinte", () => {
    // semana 1: 600 km (sobra 400); semana 2: mais 1.300 km = 1.900 em 2 semanas.
    expect(
      calculateExcessMileage({
        drivenKm: 1900,
        daysSinceFirstReading: 14,
        alreadyBilledKm: 0,
        limitPerPeriod: 1000,
        centsPerKm: 50n,
      }).excessKm,
    ).toBe(0);
  });

  it("na devolução, soma a franquia de todas as semanas", () => {
    // 3.700 km em 16 dias desde a entrega: 3 semanas, 700 km de excedente.
    expect(
      calculateExcessMileage({
        drivenKm: 3700,
        daysSinceFirstReading: 16,
        alreadyBilledKm: 0,
        limitPerPeriod: 1000,
        centsPerKm: 35n,
      }),
    ).toEqual({ periods: 3, allowanceKm: 3000, excessKm: 700, amountCents: 24500n });
  });

  it("km livre ou sem valor por km não cobra", () => {
    const base = { drivenKm: 9000, daysSinceFirstReading: 7, alreadyBilledKm: 0 };
    expect(
      calculateExcessMileage({ ...base, limitPerPeriod: null, centsPerKm: 50n }).amountCents,
    ).toBe(0n);
    expect(
      calculateExcessMileage({ ...base, limitPerPeriod: 1000, centsPerKm: 0n }).amountCents,
    ).toBe(0n);
  });
});

describe("combustível, caução e multa", () => {
  it("cobra os oitavos faltantes", () => {
    expect(fuelShortfallCents(8, 6, 2000n)).toBe(4000n);
    expect(fuelShortfallCents(4, 8, 2000n)).toBe(0n);
    expect(() => fuelShortfallCents(9, 6, 2000n)).toThrow();
  });

  it("divide a caução com a sobra na primeira parcela", () => {
    expect(splitDeposit(100000n, 1)).toEqual([100000n]);
    expect(splitDeposit(100000n, 3)).toEqual([33334n, 33333n, 33333n]);
    expect(splitDeposit(100000n, 3).reduce((a, b) => a + b, 0n)).toBe(100000n);
    expect(() => splitDeposit(100000n, 13)).toThrow();
  });

  it("repassa a multa conforme a responsabilidade", () => {
    expect(defaultDriverShareBasisPoints("DRIVER")).toBe(10000);
    expect(defaultDriverShareBasisPoints("SHARED")).toBe(5000);
    expect(defaultDriverShareBasisPoints("OWNER")).toBe(0);
    expect(trafficFineChargeCents(29347n, 10000)).toBe(29347n);
    // metade de R$ 293,47 = 146,735 -> 146,74 (half-up, igual ao round do Postgres)
    expect(trafficFineChargeCents(29347n, 5000)).toBe(14674n);
    expect(trafficFineChargeCents(29347n, 10000, 1500n)).toBe(30847n);
    expect(trafficFineChargeCents(29347n, 0, 1500n)).toBe(0n);
  });
});

describe("bloqueio por atraso", () => {
  const base = { asOf: "2026-10-20", blockAfterDaysLate: 3, isBlocked: false, blockSource: null };

  it("bloqueia quando o atraso atinge o limite", () => {
    expect(rentalBlockDecision({ ...base, oldestOpenDueDate: "2026-10-17" })).toEqual({
      action: "BLOCK",
      daysLate: 3,
    });
    expect(rentalBlockDecision({ ...base, oldestOpenDueDate: "2026-10-18" }).action).toBe("KEEP");
  });

  it("desbloqueia sozinho só o bloqueio automático", () => {
    expect(
      rentalBlockDecision({
        ...base,
        oldestOpenDueDate: null,
        isBlocked: true,
        blockSource: "AUTOMATIC",
      }).action,
    ).toBe("UNBLOCK");
    expect(
      rentalBlockDecision({
        ...base,
        oldestOpenDueDate: null,
        isBlocked: true,
        blockSource: "MANUAL",
      }).action,
    ).toBe("KEEP");
  });
});

describe("acerto final", () => {
  const item = (
    id: string,
    kind: SettlementOpenItem["kind"],
    dueDate: string,
    sequence: number,
    balance: bigint,
    hasInvoice = false,
  ): SettlementOpenItem => ({ id, kind, dueDate, sequence, balanceCents: balance, hasInvoice });

  it("compensa a caução e devolve o restante (cenário do pgTAP)", () => {
    const result = buildFinalSettlement({
      openItems: [item("fuel", "FUEL", "2026-10-21", 9, 4000n)],
      depositPaidCents: 100000n,
      depositAction: "APPLY",
    });
    expect(result).toEqual({
      applications: [{ id: "fuel", appliedCents: 4000n }],
      openBalanceBeforeOffsetCents: 4000n,
      depositAppliedCents: 4000n,
      depositRetainedCents: 0n,
      depositRefundCents: 96000n,
      remainingDueCents: 0n,
      refundOnHold: false,
      closed: true,
    });
  });

  it("compensa por vencimento e deixa saldo quando a caução não cobre", () => {
    const result = buildFinalSettlement({
      openItems: [
        item("dano", "DAMAGE", "2026-10-21", 12, 80000n),
        item("semana-3", "RENT", "2026-10-19", 3, 65000n),
        item("km", "EXCESS_MILEAGE", "2026-10-21", 11, 10000n),
      ],
      depositPaidCents: 100000n,
      depositAction: "APPLY",
    });
    expect(result.applications).toEqual([
      { id: "semana-3", appliedCents: 65000n },
      { id: "km", appliedCents: 10000n },
      { id: "dano", appliedCents: 25000n },
    ]);
    expect(result.depositRefundCents).toBe(0n);
    expect(result.refundOnHold).toBe(false);
    expect(result.remainingDueCents).toBe(55000n);
    expect(result.closed).toBe(false);
  });

  it("não compensa parcela com cobrança já emitida no gateway", () => {
    const result = buildFinalSettlement({
      openItems: [
        item("emitida", "RENT", "2026-10-19", 3, 65000n, true),
        item("multa", "TRAFFIC_FINE", "2026-10-25", 8, 29347n),
      ],
      depositPaidCents: 50000n,
      depositAction: "APPLY",
    });
    expect(result.applications).toEqual([{ id: "multa", appliedCents: 29347n }]);
    expect(result.depositRefundCents).toBe(20653n);
    expect(result.remainingDueCents).toBe(65000n);
    // há saldo emitido em aberto: a sobra fica retida até a quitação
    expect(result.refundOnHold).toBe(true);
  });

  it("retém a sobra da caução quando pedido", () => {
    const result = buildFinalSettlement({
      openItems: [item("limpeza", "CLEANING", "2026-10-21", 9, 15000n)],
      depositPaidCents: 100000n,
      depositAction: "RETAIN_ALL",
    });
    expect(result.depositAppliedCents).toBe(15000n);
    expect(result.depositRetainedCents).toBe(85000n);
    expect(result.depositRefundCents).toBe(0n);
    expect(result.closed).toBe(true);
  });

  it("devolve tudo sem compensar quando pedido", () => {
    const result = buildFinalSettlement({
      openItems: [item("limpeza", "CLEANING", "2026-10-21", 9, 15000n)],
      depositPaidCents: 100000n,
      depositAction: "REFUND_ALL",
    });
    expect(result.depositAppliedCents).toBe(0n);
    expect(result.depositRefundCents).toBe(100000n);
    expect(result.remainingDueCents).toBe(15000n);
  });

  it("ignora parcelas de caução e fecha sem caução paga", () => {
    const result = buildFinalSettlement({
      openItems: [item("caucao", "SECURITY_DEPOSIT", "2026-10-05", 2, 100000n)],
      depositPaidCents: 0n,
      depositAction: "APPLY",
    });
    expect(result.openBalanceBeforeOffsetCents).toBe(0n);
    expect(result.closed).toBe(true);
  });

  it("aplicada + retida + devolvida sempre soma a caução paga", () => {
    for (const depositAction of ["APPLY", "RETAIN_ALL", "REFUND_ALL"] as const) {
      const result = buildFinalSettlement({
        openItems: [
          item("a", "RENT", "2026-10-19", 3, 65000n),
          item("b", "DAMAGE", "2026-10-21", 9, 12345n),
        ],
        depositPaidCents: 70000n,
        depositAction,
      });
      expect(
        result.depositAppliedCents + result.depositRetainedCents + result.depositRefundCents,
      ).toBe(70000n);
    }
  });

  it("cancela só as semanas que começam depois da devolução", () => {
    expect(isFutureRentPeriod("2026-10-19", "2026-10-21")).toBe(false);
    expect(isFutureRentPeriod("2026-10-26", "2026-10-21")).toBe(true);
  });
});
