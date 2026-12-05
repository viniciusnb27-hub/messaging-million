import { describe, expect, it } from "vitest";
import { proximoHorarioDeSegmento } from "../../supabase/functions/_shared/mensagensVariadasSchedule";

describe("agendamento por segmento", () => {
  it("usa a próxima janela em horário de São Paulo", () => {
    const agora = new Date("2026-10-27T15:30:00.000Z"); // 12h30 em São Paulo
    const proximo = proximoHorarioDeSegmento(agora, [{ inicio: "14:00", fim: "17:00" }]);

    expect(proximo.toISOString()).toBe("2026-10-27T17:00:00.000Z");
  });

  it("mantém o horário atual quando já está na janela", () => {
    const agora = new Date("2026-10-27T17:30:00.000Z"); // 14h30 em São Paulo

    expect(proximoHorarioDeSegmento(agora, [{ inicio: "14:00", fim: "17:00" }])).toBe(agora);
  });

  it("leva ao primeiro horário permitido do próximo dia, sem passar das 20h", () => {
    const agora = new Date("2026-10-27T21:30:00.000Z"); // 18h30 em São Paulo
    const proximo = proximoHorarioDeSegmento(agora, [{ inicio: "09:30", fim: "11:30" }]);

    expect(proximo.toISOString()).toBe("2026-10-28T12:30:00.000Z");
  });

  it("ignora janelas inválidas e deixa a janela global 8h–20h governar", () => {
    const agora = new Date("2026-10-27T15:30:00.000Z");

    expect(proximoHorarioDeSegmento(agora, [{ inicio: "21:00", fim: "22:00" }])).toBe(agora);
  });
});
