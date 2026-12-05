import { describe, expect, it, vi } from "vitest";
import {
  buildTotals,
  channelLabel,
  groupRoasByChannel,
  parseMoneyToCents,
  parseRoasReport,
} from "../../src/lib/eva/roas";

const row = (over: Record<string, unknown>) => ({
  channel: "ANUNCIO_META",
  campaign_key: "c1",
  cost_center: "",
  spend_cents: 10000,
  leads: 10,
  conversations: 5,
  trials: null,
  signups: 2,
  sales: 2,
  revenue_cents: 8000,
  ai_cost_cents: 500,
  ...over,
});

describe("relatório de retorno", () => {
  it("totais saem das somas, não da média das razões", () => {
    const report = parseRoasReport({
      period: { start: "2026-10-01", end: "2026-10-31" },
      rows: [
        row({ roas: 0.8 }),
        row({ channel: "ANUNCIO_GOOGLE", spend_cents: 30000, revenue_cents: 60000, sales: 6 }),
      ],
    });
    expect(report.totals.spendCents).toBe(40000);
    expect(report.totals.roas).toBe(1.7);
    expect(report.totals.cacCents).toBe(Math.round((40000 + 1000) / 8));
    expect(report.totals.cplCents).toBe(2000);
    expect(report.totals.trials).toBeNull();
  });
  it("sem gasto não há ROAS nem CPL", () => {
    const totals = buildTotals(parseRoasReport({ rows: [row({ spend_cents: 0 })] }).rows);
    expect(totals.roas).toBeNull();
    expect(totals.cplCents).toBeNull();
  });
  it("custo do canal entra no CAC e linhas antigas sem o campo valem zero", () => {
    const rows = parseRoasReport({
      rows: [
        row({ channel: "DISPARO", spend_cents: 0, ai_cost_cents: 0, channel_cost_cents: 3000 }),
        row({ channel: "EMAIL", spend_cents: 0, sales: 0, ai_cost_cents: 0 }),
      ],
    }).rows;
    expect(rows[0].channelCostCents).toBe(3000);
    expect(rows[1].channelCostCents).toBe(0);
    expect(buildTotals([rows[0]]).cacCents).toBe(1500);
  });
  it("reconhece disparo e e-mail com rótulo em português", () => {
    expect(channelLabel("DISPARO")).toBe("Disparo");
    expect(channelLabel("EMAIL")).toBe("E-mail");
    const rows = parseRoasReport({
      rows: [
        row({ channel: "DISPARO", spend_cents: 0, channel_cost_cents: 3000 }),
        row({ channel: "EMAIL", spend_cents: 0, leads: 0, sales: 0, revenue_cents: 0 }),
      ],
    }).rows;
    const groups = groupRoasByChannel(rows);
    expect(groups.find((g) => g.code === "DISPARO")?.label).toBe("Disparo");
    expect(groups.find((g) => g.code === "DISPARO")?.hasActivity).toBe(true);
    expect(groups.find((g) => g.code === "EMAIL")).toBeUndefined();
  });
  it("converte dinheiro digitado", () => {
    expect(parseMoneyToCents("1.234,56")).toBe(123456);
    expect(parseMoneyToCents("50")).toBe(5000);
    expect(parseMoneyToCents("abc")).toBeNull();
  });
});
