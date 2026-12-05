import { describe, expect, it } from "vitest";
import {
  annualPriceCents,
  annualSavingsCents,
  calendarDayNumber,
  personalPlanForLives,
  prorataCents,
  quoteUpgradeProrata,
  saoPauloToday,
} from "@/lib/patient-plan-pricing";

describe("prorataCents", () => {
  it("rounds half up to the cent", () => {
    // 2000 x 15 / 30 = 1000 exactly
    expect(prorataCents(2000, 15, 30)).toBe(1000);
    // 2000 x 1 / 30 = 66,67 -> 67
    expect(prorataCents(2000, 1, 30)).toBe(67);
    // 1 x 1 / 2 = 0,5 -> 1 (half up)
    expect(prorataCents(1, 1, 2)).toBe(1);
    // 3000 x 7 / 31 = 677,419 -> 677
    expect(prorataCents(3000, 7, 31)).toBe(677);
  });

  it("refuses impossible inputs", () => {
    expect(() => prorataCents(100, 31, 30)).toThrow("invalid_prorata_input");
    expect(() => prorataCents(100, 1, 0)).toThrow("invalid_prorata_input");
    expect(() => prorataCents(-1, 1, 30)).toThrow("invalid_prorata_input");
  });
});

describe("quoteUpgradeProrata", () => {
  const individualToDual = { currentMonthlyCents: 3990, targetMonthlyCents: 5990 };

  it("charges the difference for the days left, today included", () => {
    const quote = quoteUpgradeProrata({
      ...individualToDual,
      today: "2026-11-16",
      paidCycles: [{ start: "2026-11-01", end: "2026-12-01" }],
    });
    expect(quote.lines[0]).toMatchObject({ cycleDays: 30, remainingDays: 15, amountCents: 1000 });
    expect(quote.prorataCents).toBe(1000);
  });

  it("last day of the cycle is one day", () => {
    const quote = quoteUpgradeProrata({
      ...individualToDual,
      today: "2026-11-30",
      paidCycles: [{ start: "2026-11-01", end: "2026-12-01" }],
    });
    expect(quote.lines[0]).toMatchObject({ remainingDays: 1, amountCents: 67 });
  });

  it("first day of the cycle is the whole difference", () => {
    const quote = quoteUpgradeProrata({
      ...individualToDual,
      today: "2026-11-01",
      paidCycles: [{ start: "2026-11-01", end: "2026-12-01" }],
    });
    expect(quote.prorataCents).toBe(2000);
  });

  it("February of 28 days", () => {
    const quote = quoteUpgradeProrata({
      currentMonthlyCents: 5990,
      targetMonthlyCents: 8990,
      today: "2027-02-15",
      paidCycles: [{ start: "2027-02-01", end: "2027-03-01" }],
    });
    // 3000 x 14 / 28 = 1500
    expect(quote.lines[0]).toMatchObject({ cycleDays: 28, remainingDays: 14, amountCents: 1500 });
  });

  it("month of 31 days", () => {
    const quote = quoteUpgradeProrata({
      currentMonthlyCents: 5990,
      targetMonthlyCents: 8990,
      today: "2026-12-25",
      paidCycles: [{ start: "2026-12-01", end: "2027-01-01" }],
    });
    // 3000 x 7 / 31 = 677,42 -> 677
    expect(quote.lines[0]).toMatchObject({ cycleDays: 31, remainingDays: 7, amountCents: 677 });
  });

  it("a cycle anchored on the 31st that crosses February", () => {
    // Asaas anchors on day 31: Jan 31 -> Feb 28 has 28 days.
    const quote = quoteUpgradeProrata({
      ...individualToDual,
      today: "2027-02-27",
      paidCycles: [{ start: "2027-01-31", end: "2027-02-28" }],
    });
    expect(quote.lines[0]).toMatchObject({ cycleDays: 28, remainingDays: 1, amountCents: 71 });
  });

  it("upgrading twice in the same cycle charges only the new difference", () => {
    const cycle = [{ start: "2026-11-01", end: "2026-12-01" }];
    const first = quoteUpgradeProrata({
      currentMonthlyCents: 3990,
      targetMonthlyCents: 5990,
      today: "2026-11-16",
      paidCycles: cycle,
    });
    // After the first upgrade is paid, the current plan is the Duplo.
    const second = quoteUpgradeProrata({
      currentMonthlyCents: 5990,
      targetMonthlyCents: 8990,
      today: "2026-11-21",
      paidCycles: cycle,
    });
    expect(first.prorataCents).toBe(1000);
    // 3000 x 10 / 30 = 1000
    expect(second.prorataCents).toBe(1000);
    // Never more than going straight to the Familiar on day 16.
    const straight = quoteUpgradeProrata({
      currentMonthlyCents: 3990,
      targetMonthlyCents: 8990,
      today: "2026-11-16",
      paidCycles: cycle,
    });
    expect(first.prorataCents + second.prorataCents).toBeLessThanOrEqual(straight.prorataCents);
  });

  it("a cycle paid in advance is charged in full; finished cycles are ignored", () => {
    const quote = quoteUpgradeProrata({
      ...individualToDual,
      today: "2026-11-16",
      paidCycles: [
        { start: "2026-10-01", end: "2026-11-01" },
        { start: "2026-11-01", end: "2026-12-01" },
        { start: "2026-12-01", end: "2027-01-01" },
      ],
    });
    expect(quote.lines.map((line) => line.amountCents)).toEqual([1000, 2000]);
    expect(quote.prorataCents).toBe(3000);
  });

  it("refuses a downgrade or the same plan (downgrade is next cycle only)", () => {
    const paidCycles = [{ start: "2026-11-01", end: "2026-12-01" }];
    expect(() =>
      quoteUpgradeProrata({
        currentMonthlyCents: 5990,
        targetMonthlyCents: 3990,
        today: "2026-11-02",
        paidCycles,
      }),
    ).toThrow("upgrade_requires_higher_plan");
    expect(() =>
      quoteUpgradeProrata({
        currentMonthlyCents: 5990,
        targetMonthlyCents: 5990,
        today: "2026-11-02",
        paidCycles,
      }),
    ).toThrow("upgrade_requires_higher_plan");
  });

  it("nothing is due after the paid cycle ended", () => {
    const quote = quoteUpgradeProrata({
      ...individualToDual,
      today: "2026-12-01",
      paidCycles: [{ start: "2026-11-01", end: "2026-12-01" }],
    });
    expect(quote.prorataCents).toBe(0);
  });
});

describe("annual plan", () => {
  it("is 12 months with 20% off, with the savings in reais", () => {
    expect(annualPriceCents(3990)).toBe(38304);
    expect(annualPriceCents(5990)).toBe(57504);
    expect(annualPriceCents(8990)).toBe(86304);
    expect(annualPriceCents(10890)).toBe(104544);
    expect(annualPriceCents(12790)).toBe(122784);
    expect(annualSavingsCents(3990)).toBe(9576);
  });

  it("rounds half up when 9,6 x monthly is not whole", () => {
    // 1 x 9,6 = 9,6 -> 10; 5 x 9,6 = 48
    expect(annualPriceCents(1)).toBe(10);
    expect(annualPriceCents(5)).toBe(48);
  });
});

describe("helpers", () => {
  it("São Paulo day, not the device's", () => {
    // 02:30 UTC on Nov 2 is still Nov 1 in São Paulo (UTC-3).
    expect(saoPauloToday(new Date("2026-11-02T02:30:00Z"))).toBe("2026-11-01");
    expect(saoPauloToday(new Date("2026-11-02T03:00:00Z"))).toBe("2026-11-02");
  });

  it("validates calendar days", () => {
    expect(calendarDayNumber("2027-03-01") - calendarDayNumber("2027-02-01")).toBe(28);
    expect(() => calendarDayNumber("2027-02-30")).toThrow("invalid_calendar_day");
  });

  it("maps lives to the personal plans", () => {
    expect(personalPlanForLives(2)?.planCode).toBe("DUAL");
    expect(personalPlanForLives(5)?.amountCents).toBe(12790);
    expect(personalPlanForLives(6)).toBeNull();
  });
});
