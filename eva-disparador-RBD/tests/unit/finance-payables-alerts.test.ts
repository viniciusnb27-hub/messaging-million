import { describe, expect, it } from "vitest";
import { dueLabel, readPayablesAlerts } from "../../src/lib/eva/finance/payables-alerts";

const item = {
  source: "payable",
  id: "p1",
  supplier: "LSX",
  description: "Fatura mínima",
  amountCents: 345000,
  dueDate: "2026-11-25",
  daysToDue: -2,
};

describe("card Contas a pagar: vencidas e vencendo", () => {
  it("resposta estranha ou flag desligada vira quadro desligado", () => {
    for (const value of [null, [], "x", { enabled: false }, { enabled: "true" }]) {
      const board = readPayablesAlerts(value);
      expect(board.enabled).toBe(false);
      expect(board.overdue.count).toBe(0);
      expect(board.dueSoon.items).toEqual([]);
    }
  });

  it("lê os três grupos e descarta item com valor ou origem inválidos", () => {
    const board = readPayablesAlerts({
      enabled: true,
      overdue: {
        count: 2,
        totalCents: 345000,
        items: [
          item,
          { ...item, id: "p2", source: "banco" },
          { ...item, id: "p3", amountCents: "10" },
          { ...item, id: "p4", amountCents: -1 },
        ],
      },
      dueSoon: {
        count: 1,
        totalCents: 100,
        items: [{ ...item, id: "d1", source: "debt", daysToDue: 3 }],
      },
    });
    expect(board.enabled).toBe(true);
    expect(board.overdue.items.map((i) => i.id)).toEqual(["p1"]);
    expect(board.overdue.totalCents).toBe(345000);
    expect(board.dueSoon.items[0]?.source).toBe("debt");
    expect(board.upcoming).toEqual({ count: 0, totalCents: 0, items: [] });
  });

  it("texto do prazo", () => {
    expect(dueLabel(-1)).toBe("venceu há 1 dia");
    expect(dueLabel(-4)).toBe("venceu há 4 dias");
    expect(dueLabel(0)).toBe("vence hoje");
    expect(dueLabel(1)).toBe("vence em 1 dia");
    expect(dueLabel(3)).toBe("vence em 3 dias");
  });
});
