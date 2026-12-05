// Regras puras do painel de anúncios (Aquisição). Tudo sai de eva_roas_report;
// nada é estimado: sem dado, o valor é null e a tela mostra "—".
import { buildTotals, type RoasReport, type RoasRow } from "@/lib/eva/roas";
import { businessDateOnly, businessDatePlusDays } from "@/lib/eva/business-date";

export type AdsPeriodKey = "7d" | "30d" | "90d" | "month";

export const ADS_PERIODS: ReadonlyArray<{ key: AdsPeriodKey; label: string }> = [
  { key: "7d", label: "7 dias" },
  { key: "30d", label: "30 dias" },
  { key: "90d", label: "90 dias" },
  { key: "month", label: "Este mês" },
];

export type DateRange = { start: string; end: string };

export function adsPeriodRange(key: AdsPeriodKey, now: Date = new Date()): DateRange {
  const end = businessDateOnly(now);
  if (key === "month") return { start: `${end.slice(0, 8)}01`, end };
  const days = key === "7d" ? 7 : key === "30d" ? 30 : 90;
  return { start: businessDatePlusDays(-(days - 1), now), end };
}

function dayNumber(date: string): number {
  const [y, m, d] = date.split("-").map(Number);
  return Math.round(Date.UTC(y, m - 1, d) / 86_400_000);
}

function addDays(date: string, days: number): string {
  const [y, m, d] = date.split("-").map(Number);
  return new Date(Date.UTC(y, m - 1, d + days)).toISOString().slice(0, 10);
}

/** Período anterior com o mesmo número de dias, colado no começo do atual. */
export function previousRange(range: DateRange): DateRange {
  const length = dayNumber(range.end) - dayNumber(range.start) + 1;
  return { start: addDays(range.start, -length), end: addDays(range.start, -1) };
}

/** Variação percentual; null quando não há base de comparação. */
export function deltaPct(current: number | null, previous: number | null): number | null {
  if (current === null || previous === null || previous === 0) return null;
  return Math.round(((current - previous) / Math.abs(previous)) * 1000) / 10;
}

export type AdsGroup = {
  key: string;
  channel: string;
  campaignKey: string;
  campaignName: string | null;
  totals: ReturnType<typeof buildTotals>;
};

function groupRows(
  rows: RoasRow[],
  keyOf: (row: RoasRow) => string,
  build: (key: string, items: RoasRow[]) => AdsGroup,
): AdsGroup[] {
  const buckets = new Map<string, RoasRow[]>();
  for (const row of rows) {
    const key = keyOf(row);
    buckets.set(key, [...(buckets.get(key) ?? []), row]);
  }
  return [...buckets.entries()]
    .map(([key, items]) => build(key, items))
    .sort(
      (a, b) =>
        b.totals.spendCents - a.totals.spendCents ||
        b.totals.revenueCents - a.totals.revenueCents ||
        b.totals.leads - a.totals.leads,
    );
}

export function groupByChannel(rows: RoasRow[]): AdsGroup[] {
  return groupRows(
    rows,
    (r) => r.channel,
    (key, items) => ({
      key,
      channel: key,
      campaignKey: "",
      campaignName: null,
      totals: buildTotals(items),
    }),
  );
}

/** Uma linha por canal + campanha (soma os centros de custo). */
export function groupByCampaign(rows: RoasRow[]): AdsGroup[] {
  return groupRows(
    rows,
    (r) => `${r.channel}|${r.campaignKey}`,
    (key, items) => ({
      key,
      channel: items[0].channel,
      campaignKey: items[0].campaignKey,
      campaignName: items.find((i) => i.campaignName)?.campaignName ?? null,
      totals: buildTotals(items),
    }),
  );
}

/** Só há detalhe por campanha quando alguma linha traz campanha identificada. */
export function hasCampaignGranularity(rows: RoasRow[]): boolean {
  return rows.some((r) => r.campaignKey !== "");
}

export function isAdsChannel(channel: string): boolean {
  return channel === "ANUNCIO_META" || channel === "ANUNCIO_GOOGLE";
}

/** Há conta de anúncio em uso: gasto lançado, lead de anúncio ou conta Meta ligada. */
export function hasAdsActivity(report: RoasReport | undefined, metaAccountConnected: boolean) {
  if (metaAccountConnected) return true;
  if (!report) return false;
  return report.rows.some((r) => r.spendCents > 0 || isAdsChannel(r.channel));
}

export type FunnelStep = {
  key: string;
  label: string;
  value: number;
  rateFromPrevious: number | null;
};

/** Funil com o que existe: contatos, conversas, degustações (se houver) e vendas. Cliques não existem no dado. */
export function buildFunnel(totals: RoasReport["totals"]): FunnelStep[] {
  const raw: Array<[string, string, number | null]> = [
    ["leads", "Contatos", totals.leads],
    ["conversations", "Conversas", totals.conversations],
    ["trials", "Degustações", totals.trials],
    ["sales", "Vendas", totals.sales],
  ];
  const steps: FunnelStep[] = [];
  for (const [key, label, value] of raw) {
    if (value === null) continue;
    const prev = steps[steps.length - 1];
    steps.push({
      key,
      label,
      value,
      rateFromPrevious:
        prev && prev.value > 0 ? Math.round((value / prev.value) * 1000) / 10 : null,
    });
  }
  return steps;
}

export type KpiKey = "spend" | "leads" | "cpl" | "sales" | "cac" | "roas" | "revenue";

/** Sentido bom da variação: "up" sobe é bom, "down" cair é bom, "neutral" sem julgamento. */
export const KPI_GOOD_DIRECTION: Record<KpiKey, "up" | "down" | "neutral"> = {
  spend: "neutral",
  leads: "up",
  cpl: "down",
  sales: "up",
  cac: "down",
  roas: "up",
  revenue: "up",
};

export function kpiValue(totals: RoasReport["totals"], key: KpiKey): number | null {
  switch (key) {
    case "spend":
      return totals.spendCents;
    case "leads":
      return totals.leads;
    case "cpl":
      return totals.cplCents;
    case "sales":
      return totals.sales;
    case "cac":
      return totals.cacCents;
    case "roas":
      return totals.roas;
    case "revenue":
      return totals.revenueCents;
  }
}
