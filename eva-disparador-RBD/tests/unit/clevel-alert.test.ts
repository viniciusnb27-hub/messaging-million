import { describe, expect, it } from "vitest";
import {
  centsToReais,
  maskPhone,
  parseRobots,
  reaisToCents,
  robotState,
  spendPercent,
} from "../../src/lib/eva/operacao-f14";

describe("helpers da operação (F14)", () => {
  it("mascara o telefone", () => {
    expect(maskPhone("5541999998888")).toBe("+55 41 •••••8888");
    expect(maskPhone("12")).toBe("—");
  });

  it("converte reais em centavos e calcula a porcentagem", () => {
    expect(reaisToCents("1.234,50")).toBe(123450);
    expect(reaisToCents("")).toBeNull();
    expect(reaisToCents("0")).toBeNaN();
    expect(reaisToCents("abc")).toBeNaN();
    expect(centsToReais(1990)).toBe("19,90");
    expect(spendPercent(80, 100)).toBe(80);
    expect(spendPercent(5, null)).toBeNull();
  });

  it("classifica o estado do robô", () => {
    const now = Date.parse("2026-11-01T12:00:00Z");
    const base = parseRobots({
      robots: [
        { job: "a", enabled: true, lastStatus: "success", reportedAt: "2026-11-01T11:59:00Z" },
        { job: "b", enabled: true, lastStatus: "failure", reportedAt: "2026-11-01T11:59:00Z" },
        { job: "c", enabled: false, reportedAt: "2026-11-01T11:59:00Z" },
        { job: "d", enabled: true, reportedAt: "2026-11-01T11:59:00Z" },
        { job: "e", enabled: true, lastStatus: "success", reportedAt: "2026-11-01T10:00:00Z" },
        { job: "Z Z" },
      ],
    });
    expect(base.map((r) => robotState(r, now))).toEqual([
      "ok",
      "error",
      "off",
      "waiting",
      "silent",
      "silent",
    ]);
  });
});
