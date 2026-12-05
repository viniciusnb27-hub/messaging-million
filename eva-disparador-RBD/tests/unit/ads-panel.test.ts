import { describe, expect, it } from "vitest";
import {
  adsPeriodRange,
  buildFunnel,
  deltaPct,
  groupByCampaign,
  groupByChannel,
  hasAdsActivity,
  hasCampaignGranularity,
  previousRange,
} from "@/lib/eva/ads-panel";
import { parseRoasReport } from "@/lib/eva/roas";

const row = (over: Record<string, unknown>) => ({
  channel: "ANUNCIO_META",
  campaign_key: "",
  campaign_name: null,
  cost_center: "",
  spend_cents: 0,
  leads: 0,
  conversations: 0,
  trials: null,
  signups: 0,
  sales: 0,
  revenue_cents: 0,
  ai_cost_cents: 0,
  ...over,
});

const report = parseRoasReport({
  period: { start: "2026-10-01", end: "2026-10-26" },
  rows: [
    row({
      campaign_key: "a",
      campaign_name: "Camp A",
      spend_cents: 10000,
      leads: 10,
      sales: 2,
      revenue_cents: 30000,
      conversations: 6,
    }),
    row({
      campaign_key: "a",
      cost_center: "x",
      spend_cents: 5000,
      leads: 5,
      sales: 1,
      revenue_cents: 10000,
      conversations: 3,
    }),
    row({ channel: "SITE", leads: 4, sales: 1, revenue_cents: 5000, conversations: 2 }),
  ],
});

describe("painel de anúncios: período", () => {
  it("monta o período anterior colado no atual, com o mesmo tamanho", () => {
    expect(previousRange({ start: "2026-10-20", end: "2026-10-26" })).toEqual({
      start: "2026-10-13",
      end: "2026-10-19",
    });
    expect(previousRange({ start: "2026-10-01", end: "2026-10-26" })).toEqual({
      start: "2026-09-05",
      end: "2026-09-30",
    });
  });

  it("30 dias termina hoje e este mês começa no dia 1", () => {
    const now = new Date("2026-10-26T15:00:00Z");
    expect(adsPeriodRange("30d", now)).toEqual({ start: "2026-09-27", end: "2026-10-26" });
    expect(adsPeriodRange("month", now)).toEqual({ start: "2026-10-01", end: "2026-10-26" });
  });
});

describe("painel de anúncios: números", () => {
  it("variação percentual e sem base", () => {
    expect(deltaPct(150, 100)).toBe(50);
    expect(deltaPct(50, 100)).toBe(-50);
    expect(deltaPct(10, 0)).toBeNull();
    expect(deltaPct(null, 5)).toBeNull();
  });

  it("agrupa por canal somando e recalcula razões sobre as somas", () => {
    const channels = groupByChannel(report.rows);
    expect(channels.map((c) => c.channel)).toEqual(["ANUNCIO_META", "SITE"]);
    const meta = channels[0].totals;
    expect(meta.spendCents).toBe(15000);
    expect(meta.leads).toBe(15);
    expect(meta.cplCents).toBe(1000);
    expect(meta.roas).toBe(2.67);
    expect(channels[1].totals.cplCents).toBeNull();
  });

  it("agrupa por campanha somando os centros de custo", () => {
    const campaigns = groupByCampaign(report.rows);
    expect(campaigns).toHaveLength(2);
    expect(campaigns[0].campaignName).toBe("Camp A");
    expect(campaigns[0].totals.sales).toBe(3);
    expect(hasCampaignGranularity(report.rows)).toBe(true);
    expect(hasCampaignGranularity(report.rows.filter((r) => r.channel === "SITE"))).toBe(false);
  });

  it("funil usa só o que existe e não inventa cliques", () => {
    const steps = buildFunnel(report.totals);
    expect(steps.map((s) => s.key)).toEqual(["leads", "conversations", "sales"]);
    expect(steps[1].rateFromPrevious).toBe(57.9);
  });

  it("detecta conta de anúncio em uso", () => {
    expect(hasAdsActivity(undefined, false)).toBe(false);
    expect(hasAdsActivity(undefined, true)).toBe(true);
    expect(hasAdsActivity(report, false)).toBe(true);
    const siteOnly = parseRoasReport({ rows: [row({ channel: "SITE", leads: 2 })] });
    expect(hasAdsActivity(siteOnly, false)).toBe(false);
  });
});
