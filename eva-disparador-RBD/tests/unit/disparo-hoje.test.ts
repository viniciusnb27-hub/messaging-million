import { describe, expect, it } from "vitest";
import {
  alertMessage,
  chipsSummary,
  formatCents,
  normalizeDisparoHoje,
  percentOf,
} from "@/lib/eva/campaigns/disparo-hoje";

describe("painel Hoje do disparo", () => {
  it("normaliza o JSON do banco e tolera campos faltando", () => {
    const empty = normalizeDisparoHoje(null);
    expect(empty.sent).toBe(0);
    expect(empty.alerts).toEqual([]);
    expect(empty.aiCost.capCents).toBeNull();

    const data = normalizeDisparoHoje({
      sent: "420",
      goal: 1400,
      replies: 31,
      aiCost: { cents: "1250", calls: 80, capCents: null, status: "ok" },
      chips: { active: 10, paused: 1, blocked: 0, offline: 2, warming: 3, total: 13 },
      alerts: [{ code: "sair_alto", level: "alert", value: "4.2", limit: 3 }],
    });
    expect(data.sent).toBe(420);
    expect(data.aiCost.cents).toBe(1250);
    expect(data.chips.total).toBe(13);
    expect(data.alerts[0]).toMatchObject({ code: "sair_alto", value: 4.2, limit: 3 });
  });

  it("calcula o progresso da meta sem passar de 100 nem dividir por zero", () => {
    expect(percentOf(70, 140)).toBe(50);
    expect(percentOf(300, 140)).toBe(100);
    expect(percentOf(10, 0)).toBe(0);
    expect(percentOf(0, 140)).toBe(0);
  });

  it("escreve os alertas em português, sem código", () => {
    const sair = alertMessage({ code: "sair_alto", level: "alert", value: 4.2, limit: 3 });
    expect(sair).toContain("4,2%");
    expect(sair).toContain("3%");
    expect(alertMessage({ code: "bloqueio_alto", level: "alert", value: 25, limit: 10 })).toMatch(
      /pausados ou bloqueados/,
    );
    expect(
      alertMessage({ code: "custo_ia_estourado", level: "alert", value: 15000, limit: 10000 }),
    ).toContain("passou do teto");
    expect(alertMessage({ code: "x", level: "warning", value: 0, limit: null })).not.toMatch(/_/);
  });

  it("resume a saúde dos números e formata dinheiro", () => {
    expect(
      chipsSummary({ active: 1, paused: 2, blocked: 1, offline: 0, warming: 0, total: 4 }),
    ).toBe("1 ativo · 2 pausados · 1 bloqueado");
    expect(
      chipsSummary({ active: 0, paused: 0, blocked: 0, offline: 0, warming: 0, total: 0 }),
    ).toBe("0 ativos");
    expect(formatCents(1250).replace(/\s/g, " ")).toBe("R$ 12,50");
  });
});
