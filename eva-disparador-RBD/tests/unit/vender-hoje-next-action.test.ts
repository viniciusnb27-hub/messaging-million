import { describe, expect, it } from "vitest";
import {
  defaultLocalInputValue,
  endOfSaoPauloDay,
  nextActionAtFor,
  nextActionFromLocalInput,
  resolveNextActionPresets,
} from "@/lib/eva/vender/next-action";

describe("próxima ação em 1 toque (America/Sao_Paulo)", () => {
  it("daqui 1 hora soma 60 minutos exatos", () => {
    const now = new Date("2026-11-09T15:20:00.000Z");
    expect(nextActionAtFor("in_1h", now)).toBe("2026-11-09T16:20:00.000Z");
  });

  it("amanhã 9h é 12:00Z (UTC-3), de manhã ou à noite em São Paulo", () => {
    expect(nextActionAtFor("tomorrow_9", new Date("2026-11-09T13:00:00.000Z"))).toBe(
      "2026-11-10T12:00:00.000Z",
    );
    // 23:30 em São Paulo ainda é dia 9 lá, embora já seja dia 10 em UTC.
    expect(nextActionAtFor("tomorrow_9", new Date("2026-11-10T02:30:00.000Z"))).toBe(
      "2026-11-10T12:00:00.000Z",
    );
  });

  it("às 00:30 em São Paulo (03:30Z) o dia de parede já virou", () => {
    expect(nextActionAtFor("tomorrow_9", new Date("2026-11-10T03:30:00.000Z"))).toBe(
      "2026-11-11T12:00:00.000Z",
    );
  });

  it("vira o mês e o ano", () => {
    expect(nextActionAtFor("tomorrow_9", new Date("2026-12-31T20:00:00.000Z"))).toBe(
      "2027-01-01T12:00:00.000Z",
    );
    expect(nextActionAtFor("in_3d", new Date("2026-11-29T15:00:00.000Z"))).toBe(
      "2026-12-02T12:00:00.000Z",
    );
    expect(nextActionAtFor("in_1w", new Date("2026-11-27T15:00:00.000Z"))).toBe(
      "2026-12-04T12:00:00.000Z",
    );
  });

  it("resolve os 4 presets na ordem do contrato", () => {
    const presets = resolveNextActionPresets(new Date("2026-11-09T13:00:00.000Z"));
    expect(presets.map((preset) => preset.key)).toEqual(["in_1h", "tomorrow_9", "in_3d", "in_1w"]);
    expect(presets[1]?.label).toBe("Amanhã 9h");
  });

  it("data livre é lida como hora de São Paulo e recusa passado e lixo", () => {
    const now = new Date("2026-11-09T13:00:00.000Z");
    expect(nextActionFromLocalInput("2026-11-10T14:30", now)).toBe("2026-11-10T17:30:00.000Z");
    expect(nextActionFromLocalInput("2026-11-09T09:00", now)).toBeNull();
    expect(nextActionFromLocalInput("", now)).toBeNull();
    expect(nextActionFromLocalInput("amanha", now)).toBeNull();
    expect(nextActionFromLocalInput("2026-13-10T10:00", now)).toBeNull();
  });

  it("valor padrão do campo é daqui 1 hora em hora de São Paulo", () => {
    expect(defaultLocalInputValue(new Date("2026-11-09T13:10:00.000Z"))).toBe("2026-11-09T11:10");
  });

  it("fim do dia de hoje é 23:59:59.999 de São Paulo", () => {
    expect(endOfSaoPauloDay(new Date("2026-11-09T13:00:00.000Z")).toISOString()).toBe(
      "2026-11-10T02:59:59.999Z",
    );
  });
});
