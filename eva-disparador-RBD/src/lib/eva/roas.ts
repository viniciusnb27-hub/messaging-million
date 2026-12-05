import { supabase } from "@/integrations/supabase/client";
import { evaRpc } from "@/integrations/supabase/rpc";
import { num, numOrNull, rec } from "@/lib/eva/json-parse";

export type RoasRow = {
  channel: string;
  campaignKey: string;
  campaignName: string | null;
  costCenter: string;
  spendCents: number;
  leads: number;
  conversations: number;
  trials: number | null;
  signups: number;
  sales: number;
  revenueCents: number;
  aiCostCents: number;
  /** Custo mensal de chip (DISPARO) ou e-mail (EMAIL) rateado pelas vendas do canal. */
  channelCostCents: number;
  cplCents: number | null;
  cacCents: number | null;
  roas: number | null;
  ltvEstimatedCents: number | null;
};

export type RoasReport = {
  start: string;
  end: string;
  rows: RoasRow[];
  totals: Omit<RoasRow, "channel" | "campaignKey" | "campaignName" | "costCenter" | "trials"> & {
    trials: number | null;
  };
};

/** Média ponderada correta: razões do total saem das somas, nunca da média das razões. */
export function buildTotals(rows: RoasRow[]): RoasReport["totals"] {
  const sum = (pick: (row: RoasRow) => number) => rows.reduce((acc, row) => acc + pick(row), 0);
  const spendCents = sum((r) => r.spendCents);
  const leads = sum((r) => r.leads);
  const sales = sum((r) => r.sales);
  const revenueCents = sum((r) => r.revenueCents);
  const aiCostCents = sum((r) => r.aiCostCents);
  const channelCostCents = sum((r) => r.channelCostCents);
  const ltvRows = rows.filter((r) => r.sales > 0 && r.ltvEstimatedCents !== null);
  const ltvSales = ltvRows.reduce((acc, r) => acc + r.sales, 0);
  return {
    spendCents,
    leads,
    conversations: sum((r) => r.conversations),
    trials: rows.some((r) => r.trials !== null) ? sum((r) => r.trials ?? 0) : null,
    signups: sum((r) => r.signups),
    sales,
    revenueCents,
    aiCostCents,
    channelCostCents,
    cplCents: leads > 0 && spendCents > 0 ? Math.round(spendCents / leads) : null,
    cacCents:
      sales > 0 && spendCents + aiCostCents + channelCostCents > 0
        ? Math.round((spendCents + aiCostCents + channelCostCents) / sales)
        : null,
    roas: spendCents > 0 ? Math.round((revenueCents / spendCents) * 100) / 100 : null,
    ltvEstimatedCents:
      ltvSales > 0
        ? Math.round(
            ltvRows.reduce((acc, r) => acc + (r.ltvEstimatedCents ?? 0) * r.sales, 0) / ltvSales,
          )
        : null,
  };
}

export function parseRoasReport(raw: unknown): RoasReport {
  const root = rec(raw);
  const period = rec(root.period);
  const list = Array.isArray(root.rows) ? root.rows : [];
  const rows: RoasRow[] = list.map((item) => {
    const r = rec(item);
    return {
      channel: String(r.channel ?? "NAO_INFORMADO"),
      campaignKey: String(r.campaign_key ?? ""),
      campaignName: typeof r.campaign_name === "string" ? r.campaign_name : null,
      costCenter: String(r.cost_center ?? ""),
      spendCents: num(r.spend_cents),
      leads: num(r.leads),
      conversations: num(r.conversations),
      trials: numOrNull(r.trials),
      signups: num(r.signups),
      sales: num(r.sales),
      revenueCents: num(r.revenue_cents),
      aiCostCents: num(r.ai_cost_cents),
      channelCostCents: num(r.channel_cost_cents),
      cplCents: numOrNull(r.cpl_cents),
      cacCents: numOrNull(r.cac_cents),
      roas: numOrNull(r.roas),
      ltvEstimatedCents: numOrNull(r.ltv_estimated_cents),
    };
  });
  return {
    start: String(period.start ?? ""),
    end: String(period.end ?? ""),
    rows,
    totals: buildTotals(rows),
  };
}

export async function fetchRoasReport(
  empresaId: string,
  start: string,
  end: string,
): Promise<RoasReport> {
  const { data, error } = await evaRpc("eva_roas_report", {
    p_empresa_id: empresaId,
    p_start: start,
    p_end: end,
  });
  if (error) throw new Error(error.message);
  return parseRoasReport(data);
}

export type ManualSpendInput = {
  empresaId: string;
  date: string;
  channel: string;
  campaignKey: string;
  costCenter: string;
  amountCents: number;
  userId: string;
};

/** Lançamento manual de gasto; o mesmo dia/canal/campanha/centro substitui o valor. */
export async function saveManualSpend(input: ManualSpendInput): Promise<void> {
  const table = supabase.from("eva_ads_spend_daily" as never) as unknown as {
    upsert: (
      row: Record<string, unknown>,
      options: { onConflict: string },
    ) => PromiseLike<{ error: { message: string } | null }>;
  };
  const { error } = await table.upsert(
    {
      empresa_id: input.empresaId,
      spend_date: input.date,
      channel: input.channel,
      campaign_key: input.campaignKey,
      campaign_name: input.campaignKey || null,
      cost_center: input.costCenter,
      amount_cents: input.amountCents,
      source: "manual",
      created_by: input.userId,
      updated_at: new Date().toISOString(),
    },
    { onConflict: "empresa_id,spend_date,channel,campaign_key,cost_center,source" },
  );
  if (error) throw new Error(error.message);
}

/** "1.234,56" ou "1234.56" -> centavos; null se inválido. */
export function parseMoneyToCents(text: string): number | null {
  const cleaned = text.trim().replace(/[^\d.,]/g, "");
  if (!cleaned) return null;
  const normalized =
    cleaned.includes(",") || /^\d{1,3}(?:\.\d{3})+$/.test(cleaned)
      ? cleaned.replace(/\./g, "").replace(",", ".")
      : cleaned;
  const value = Number(normalized);
  return Number.isFinite(value) && value >= 0 ? Math.round(value * 100) : null;
}

export const CHANNEL_LABELS: Record<string, string> = {
  ANUNCIO_META: "Meta Ads",
  ANUNCIO_GOOGLE: "Google Ads",
  SITE: "Site",
  LANDING: "Landing",
  REDES: "Redes",
  WHATSAPP: "WhatsApp",
  INDICACAO: "Indicação",
  IMPORTACAO_LSX: "Importação LSX",
  VENDEDOR: "Vendedor",
  REVENDA: "Revenda",
  FRANQUIA: "Franquia",
  DISPARO: "Disparo",
  EMAIL: "E-mail",
  OUTRO: "Outro",
  NAO_INFORMADO: "Sem origem",
};

export function channelLabel(channel: string): string {
  return CHANNEL_LABELS[channel] ?? channel;
}

/** Canais do "retorno por canal" da Diretoria, na ordem em que aparecem. */
export const RETURN_CHANNELS: Array<{ code: string; label: string }> = [
  { code: "ANUNCIO_META", label: "Meta Ads" },
  { code: "ANUNCIO_GOOGLE", label: "Google Ads" },
  { code: "SITE", label: "Site" },
  { code: "WHATSAPP", label: "WhatsApp" },
  { code: "INDICACAO", label: "Indicação" },
  { code: "REVENDA", label: "Revenda" },
  { code: "FRANQUIA", label: "Franquia" },
  { code: "IMPORTACAO_LSX", label: "Importação LSX" },
  { code: "VENDEDOR", label: "Vendedor" },
];

export type ChannelReturn = {
  code: string;
  label: string;
  totals: RoasReport["totals"];
  /** Tem lead, gasto ou receita no período; sem isso o canal não mostra número nenhum. */
  hasActivity: boolean;
};

const CHANNEL_ALIASES: Record<string, string> = { LANDING: "SITE" };

/**
 * Agrupa as linhas do eva_roas_report (canal x campanha) por canal. Receita, clientes (vendas
 * pagas), CAC e ROAS saem das somas do canal (buildTotals), nunca da média das campanhas.
 * Canais fora da lista (redes, outro, sem origem) entram só quando têm movimento, para o total
 * bater com a Aquisição.
 */
export function groupRoasByChannel(rows: RoasRow[]): ChannelReturn[] {
  const buckets = new Map<string, RoasRow[]>();
  for (const row of rows ?? []) {
    const code = CHANNEL_ALIASES[row.channel] ?? row.channel;
    buckets.set(code, [...(buckets.get(code) ?? []), row]);
  }
  const known = new Set(RETURN_CHANNELS.map((channel) => channel.code));
  const build = (code: string, label: string): ChannelReturn => {
    const bucket = buckets.get(code) ?? [];
    const totals = buildTotals(bucket);
    return {
      code,
      label,
      totals,
      hasActivity:
        totals.leads > 0 ||
        totals.spendCents > 0 ||
        totals.channelCostCents > 0 ||
        totals.revenueCents > 0,
    };
  };
  const extras = [...buckets.keys()]
    .filter((code) => !known.has(code))
    .map((code) => build(code, channelLabel(code)))
    .filter((channel) => channel.hasActivity);
  return [...RETURN_CHANNELS.map((channel) => build(channel.code, channel.label)), ...extras];
}
