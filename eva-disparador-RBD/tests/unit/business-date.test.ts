// @vitest-environment node
import { describe, expect, it } from "vitest";
import {
  businessDateOnly,
  businessDatePlusDays,
  businessLastCoveredDay,
  businessWeekStart,
  formatBusinessDate,
} from "../../src/lib/eva/business-date";

describe("datas de negócio em São Paulo", () => {
  it("às 22h de Brasília ainda é o mesmo dia, embora em UTC já seja o seguinte", () => {
    // 2026-03-31 22:30 em São Paulo (UTC-3) = 2026-04-01 01:30 UTC
    const late = new Date("2026-04-01T01:30:00Z");
    expect(late.toISOString().slice(0, 10)).toBe("2026-04-01");
    expect(businessDateOnly(late)).toBe("2026-03-31");
  });

  it("soma dias sobre o dia civil de São Paulo", () => {
    const late = new Date("2026-04-01T01:30:00Z");
    expect(businessDatePlusDays(1, late)).toBe("2026-04-01");
    expect(businessDatePlusDays(-31, late)).toBe("2026-02-28");
  });

  it("início da semana é a segunda-feira de São Paulo", () => {
    // 2026-10-19 é segunda-feira. 22h de domingo 18/10 em SP = 01:00Z de 19/10.
    const sundayNightSP = new Date("2026-10-19T01:00:00Z");
    expect(businessWeekStart(sundayNightSP)).toBe("2026-10-12");
    // Terça 20/10 às 10h SP.
    expect(businessWeekStart(new Date("2026-10-20T13:00:00Z"))).toBe("2026-10-19");
    // Segunda 19/10 às 22h SP (01:00Z de terça 20/10) continua na semana de 19/10.
    expect(businessWeekStart(new Date("2026-10-20T01:00:00Z"))).toBe("2026-10-19");
  });

  it("formata data pura e timestamp sem RangeError (FIN-03/04, GES-08)", () => {
    expect(formatBusinessDate("2026-10-25")).toBe("25/10/2026");
    // created_at vem como timestamptz; 01:30Z de 01/04 ainda é 31/03 em SP.
    expect(formatBusinessDate("2026-04-01T01:30:00+00:00")).toBe("31/03/2026");
    expect(formatBusinessDate("2026-10-23T18:04:11.123456+00:00")).toBe("23/10/2026");
    expect(formatBusinessDate(null)).toBe("Sem data");
    expect(formatBusinessDate("não é data")).toBe("Sem data");
  });

  it("último dia coberto é a véspera do fim exclusivo em São Paulo", () => {
    // Período pago termina às 00:00 de 07/11 em São Paulo (03:00Z): coberto até 06/11.
    expect(businessLastCoveredDay("2026-11-07T03:00:00Z")).toBe("2026-11-06");
    // Fim antigo à meia-noite UTC (21:00 de 06/11 em SP) também dá 06/11.
    expect(businessLastCoveredDay("2026-11-07T00:00:00Z")).toBe("2026-11-06");
    expect(businessLastCoveredDay("2026-11-07T03:00:01Z")).toBe("2026-11-07");
    expect(businessLastCoveredDay("não é data")).toBeNull();
  });
});
