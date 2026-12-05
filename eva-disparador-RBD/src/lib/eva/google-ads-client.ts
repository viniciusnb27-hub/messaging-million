import { evaRpc } from "@/integrations/supabase/rpc";
import { formatMoneyCents } from "@/lib/eva/v11/format";

/**
 * Google Ads na Eva, fonte de dados de gasto, métricas e controles (ROI, CAC e ROAS são do #809) (migration 20261026340000, flags eva.google_ads_sync e eva.google_ads_controls,
 * ambas OFF). O navegador só lê o relatório e pede/confirma mudanças pelas RPCs; quem fala com o
 * Google é a Edge Function eva-google-ads-sync, com os segredos do servidor.
 */
export type GoogleAdsRow = {
  campaignId: string;
  name: string;
  status: string | null;
  dailyBudgetCents: number | null;
  spendCents: number;
  clicks: number;
  impressions: number;
  conversions: number;
  cpcCents: number | null;
  costPerConversionCents: number | null;
};

export type GoogleAdsReport = {
  rows: GoogleAdsRow[];
  totals: { spendCents: number; clicks: number; conversions: number };
};

export type GoogleAdsLimits = {
  maxBudgetChangePct: number;
  maxDailyBudgetCents: number;
  maxChangesPerDay: number;
};

export type GoogleAdsChangeRequest = {
  id: string;
  campaignId: string;
  campaignName: string;
  action: "pause" | "enable" | "set_budget";
  fromBudgetCents: number | null;
  toBudgetCents: number | null;
  reason: string;
  status: "pending" | "confirmed" | "applying";
};

export type GoogleAdsOverview = {
  syncEnabled: boolean;
  controlsEnabled: boolean;
  customerConfigured: boolean;
  lastSyncAt: string | null;
  limits: GoogleAdsLimits;
  isCLevel: boolean;
  openRequests: GoogleAdsChangeRequest[];
};

export type GoogleAdsRecommendation = {
  campaignId: string;
  tone: "danger" | "warning" | "success" | "neutral";
  text: string;
};

export const formatGoogleAdsMoney = formatMoneyCents;
const brl = formatMoneyCents;

/** Piso de gasto para recomendar qualquer coisa: abaixo disso falta dado. */
export const RECOMMENDATION_MIN_SPEND_CENTS = 5000;

/**
 * Sugestões simples, em português, só com o que o Google informa (gasto, cliques, conversões do
 * próprio Google). Retorno sobre venda (CAC, ROAS) é do ROI (#809). Nunca age sozinha: o dono
 * decide e, se quiser mudar a campanha, o pedido passa pela confirmação da Diretoria.
 */
export function recommendCampaigns(rows: GoogleAdsRow[]): GoogleAdsRecommendation[] {
  const out: GoogleAdsRecommendation[] = [];
  const withConversions = rows.filter((row) => row.costPerConversionCents !== null);
  const average = withConversions.length
    ? withConversions.reduce((sum, row) => sum + (row.costPerConversionCents ?? 0), 0) /
      withConversions.length
    : null;
  for (const row of rows) {
    if (row.status === "PAUSED") continue;
    if (row.spendCents < RECOMMENDATION_MIN_SPEND_CENTS) {
      out.push({
        campaignId: row.campaignId,
        tone: "neutral",
        text: `${row.name}: pouco gasto (${brl(row.spendCents)}) para decidir. Deixe rodar mais alguns dias.`,
      });
    } else if (row.clicks === 0) {
      out.push({
        campaignId: row.campaignId,
        tone: "danger",
        text: `${row.name}: gastou ${brl(row.spendCents)} sem nenhum clique. Confira o anúncio e a segmentação.`,
      });
    } else if (row.conversions === 0) {
      out.push({
        campaignId: row.campaignId,
        tone: "warning",
        text: `${row.name}: ${row.clicks} cliques e nenhuma conversão. Confira a landing page e o rastreio antes de cortar o orçamento.`,
      });
    } else if (
      average !== null &&
      row.costPerConversionCents !== null &&
      row.costPerConversionCents <= average * 0.7
    ) {
      out.push({
        campaignId: row.campaignId,
        tone: "success",
        text: `${row.name}: converte por ${brl(row.costPerConversionCents)}, bem abaixo da média das campanhas. Boa candidata a ganhar orçamento, de pouco em pouco. Confirme o retorno em vendas no ROI.`,
      });
    } else if (
      average !== null &&
      row.costPerConversionCents !== null &&
      row.costPerConversionCents >= average * 1.5
    ) {
      out.push({
        campaignId: row.campaignId,
        tone: "danger",
        text: `${row.name}: cada conversão custa ${brl(row.costPerConversionCents)}, bem acima da média. Considere reduzir o orçamento.`,
      });
    } else {
      out.push({
        campaignId: row.campaignId,
        tone: "neutral",
        text: `${row.name}: custo por conversão dentro do esperado. Acompanhe.`,
      });
    }
  }
  return out;
}

type Json = Record<string, unknown>;

const ERROR_TEXT: Record<string, string> = {
  google_ads_forbidden: "Você não tem permissão para isso nesta empresa.",
  google_ads_controls_disabled: "Os controles do Google Ads estão desligados.",
  google_ads_campaign_unknown: "Campanha não encontrada. Aguarde a próxima leitura diária.",
  google_ads_reason_required: "Escreva o motivo (mínimo 5 caracteres). Ele fica registrado.",
  google_ads_budget_invalid: "Informe um orçamento diário maior que zero.",
  google_ads_budget_above_cap: "O orçamento passa do teto diário configurado.",
  google_ads_budget_change_too_large: "A mudança passa do limite percentual permitido de uma vez.",
  google_ads_budget_unknown: "Ainda não sabemos o orçamento atual desta campanha.",
  google_ads_daily_change_limit: "O limite de mudanças por dia foi atingido.",
  google_ads_already_paused: "A campanha já está pausada.",
  google_ads_already_enabled: "A campanha já está ativa.",
  google_ads_request_not_pending: "Este pedido já foi decidido.",
};

export function googleAdsErrorMessage(error: unknown): string {
  const message = (error as { message?: string } | null)?.message ?? "";
  const code = Object.keys(ERROR_TEXT).find((key) => message.includes(key));
  return code ? ERROR_TEXT[code] : "Não foi possível concluir. Tente de novo.";
}

function unwrap(result: { data: unknown; error: unknown }): Json {
  if (result.error) throw new Error(googleAdsErrorMessage(result.error));
  return (result.data ?? {}) as Json;
}

const asNumber = (value: unknown, fallback = 0) => (value == null ? fallback : Number(value));
const asNullableNumber = (value: unknown) => (value == null ? null : Number(value));

export function parseGoogleAdsReport(data: Json): GoogleAdsReport {
  const rows = Array.isArray(data.rows) ? (data.rows as Json[]) : [];
  const totals = (data.totals ?? {}) as Json;
  return {
    rows: rows.map((row) => ({
      campaignId: String(row.campaign_id),
      name: String(row.campaign_name ?? row.campaign_id),
      status: (row.status as string | null) ?? null,
      dailyBudgetCents: asNullableNumber(row.daily_budget_cents),
      spendCents: asNumber(row.spend_cents),
      clicks: asNumber(row.clicks),
      impressions: asNumber(row.impressions),
      conversions: asNumber(row.conversions),
      cpcCents: asNullableNumber(row.cpc_cents),
      costPerConversionCents: asNullableNumber(row.cost_per_conversion_cents),
    })),
    totals: {
      spendCents: asNumber(totals.spend_cents),
      clicks: asNumber(totals.clicks),
      conversions: asNumber(totals.conversions),
    },
  };
}

export async function fetchGoogleAdsReport(
  empresaId: string,
  start: string,
  end: string,
): Promise<GoogleAdsReport> {
  return parseGoogleAdsReport(
    unwrap(
      await evaRpc("eva_google_ads_campaigns", {
        p_empresa_id: empresaId,
        p_start: start,
        p_end: end,
      }),
    ),
  );
}

export async function fetchGoogleAdsOverview(empresaId: string): Promise<GoogleAdsOverview> {
  const data = unwrap(await evaRpc("eva_google_ads_overview", { p_empresa_id: empresaId }));
  const limits = (data.limits ?? {}) as Json;
  const open = Array.isArray(data.open_requests) ? (data.open_requests as Json[]) : [];
  return {
    syncEnabled: data.sync_enabled === true,
    controlsEnabled: data.controls_enabled === true,
    customerConfigured: data.customer_configured === true,
    lastSyncAt: (data.last_sync_at as string | null) ?? null,
    limits: {
      maxBudgetChangePct: asNumber(limits.max_budget_change_pct, 30),
      maxDailyBudgetCents: asNumber(limits.max_daily_budget_cents, 50000),
      maxChangesPerDay: asNumber(limits.max_changes_per_day, 10),
    },
    isCLevel: data.is_c_level === true,
    openRequests: open.map((r) => ({
      id: String(r.id),
      campaignId: String(r.campaign_id),
      campaignName: String(r.campaign_name),
      action: r.action as GoogleAdsChangeRequest["action"],
      fromBudgetCents: asNullableNumber(r.from_budget_cents),
      toBudgetCents: asNullableNumber(r.to_budget_cents),
      reason: String(r.reason),
      status: r.status as GoogleAdsChangeRequest["status"],
    })),
  };
}

export async function requestGoogleAdsChange(input: {
  empresaId: string;
  campaignId: string;
  action: "pause" | "enable" | "set_budget";
  newDailyBudgetCents?: number;
  reason: string;
}): Promise<void> {
  unwrap(
    await evaRpc("eva_google_ads_request_change", {
      p_empresa_id: input.empresaId,
      p_campaign_id: input.campaignId,
      p_action: input.action,
      p_new_daily_budget_cents: input.newDailyBudgetCents ?? null,
      p_reason: input.reason,
    }),
  );
}

export async function decideGoogleAdsChange(
  requestId: string,
  approve: boolean,
  note?: string,
): Promise<void> {
  unwrap(
    await evaRpc("eva_google_ads_decide_change", {
      p_request_id: requestId,
      p_approve: approve,
      p_note: note ?? null,
    }),
  );
}

export const GOOGLE_ADS_ACTION_LABELS: Record<GoogleAdsChangeRequest["action"], string> = {
  pause: "Pausar",
  enable: "Ativar",
  set_budget: "Mudar orçamento diário",
};
