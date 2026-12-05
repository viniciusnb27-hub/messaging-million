import { supabase } from "@/integrations/supabase/client";
import { evaRpc } from "@/integrations/supabase/rpc";
import { num, numOrNull, rec, str } from "@/lib/eva/json-parse";
import { formatMoneyCents } from "@/lib/eva/v11/format";

// Campanhas do Facebook e do Instagram (flag eva.meta_ads). Leitura por
// eva_meta_ads_report; controles em dois passos: a Diretoria pede
// (eva_meta_ads_action_request) e confirma pela Edge eva-meta-ads, que aplica na Meta.

export type MetaCampaign = {
  id: string;
  name: string;
  status: string | null;
  effectiveStatus: string | null;
  dailyBudgetCents: number | null;
  spendCents: number;
  impressions: number;
  clicks: number;
  ctr: number | null;
  cpcCents: number | null;
  metaLeads: number;
  metaConversions: number;
  leads: number;
  sales: number;
  revenueCents: number;
  cplCents: number | null;
  cacCents: number | null;
  roas: number | null;
  ltvEstimatedCents: number | null;
};

export type MetaChild = {
  id: string;
  name: string;
  campaignId: string | null;
  status: string | null;
  effectiveStatus: string | null;
  dailyBudgetCents: number | null;
  spendCents: number;
  impressions: number;
  clicks: number;
  ctr: number | null;
  cpcCents: number | null;
  metaLeads: number;
  metaConversions: number;
};

export type MetaAction = {
  id: string;
  objectId: string;
  objectName: string | null;
  action: "pause" | "activate" | "set_daily_budget";
  fromBudgetCents: number | null;
  toBudgetCents: number | null;
  status: "requested" | "executing" | "done" | "failed" | "cancelled" | "expired";
  requestedAt: string;
  confirmedAt: string | null;
  errorCode: string | null;
};

export type MetaSettings = {
  maxDailyBudgetCents: number;
  maxIncreasePct: number;
  adAccountIds: string[];
  lastSyncAt: string | null;
};

export type MetaAdsReport = {
  access: { manager: boolean; diretoria: boolean; enabled: boolean };
  settings: MetaSettings;
  assets: Array<{ kind: "ad_account" | "page" | "instagram"; id: string; name: string | null }>;
  roiSource: "eva_roas_report" | "pendente";
  campaigns: MetaCampaign[];
  adsets: MetaChild[];
  ads: MetaChild[];
  unmatched: { leads: number; sales: number; revenueCents: number };
  actions: MetaAction[];
};

const list = (value: unknown) => (Array.isArray(value) ? value.map(rec) : []);

function child(row: Record<string, unknown>): MetaChild {
  return {
    id: String(row.id ?? ""),
    name: str(row.name) ?? String(row.id ?? ""),
    campaignId: str(row.campaign_id),
    status: str(row.status),
    effectiveStatus: str(row.effective_status),
    dailyBudgetCents: numOrNull(row.daily_budget_cents),
    spendCents: num(row.spend_cents),
    impressions: num(row.impressions),
    clicks: num(row.clicks),
    ctr: numOrNull(row.ctr),
    cpcCents: numOrNull(row.cpc_cents),
    metaLeads: num(row.meta_leads),
    metaConversions: num(row.meta_conversions),
  };
}

export function parseMetaAdsReport(raw: unknown): MetaAdsReport {
  const data = rec(raw);
  const access = rec(data.access);
  const settings = rec(data.settings);
  const unmatched = rec(data.unmatched);
  return {
    access: {
      manager: access.manager === true,
      diretoria: access.diretoria === true,
      enabled: access.enabled === true,
    },
    settings: {
      maxDailyBudgetCents: numOrNull(settings.max_daily_budget_cents) ?? 20000,
      maxIncreasePct: numOrNull(settings.max_increase_pct) ?? 50,
      adAccountIds: Array.isArray(settings.ad_account_ids)
        ? settings.ad_account_ids.map(String)
        : [],
      lastSyncAt: str(settings.last_sync_at),
    },
    assets: list(data.assets).map((a) => ({
      kind: a.kind as "ad_account" | "page" | "instagram",
      id: String(a.id ?? ""),
      name: str(a.name),
    })),
    roiSource: data.roi_source === "eva_roas_report" ? "eva_roas_report" : "pendente",
    campaigns: list(data.campaigns).map((row) => ({
      ...child(row),
      metaConversions: num(row.meta_registrations) + num(row.meta_trials) + num(row.meta_purchases),
      leads: num(row.leads),
      sales: num(row.sales),
      revenueCents: num(row.revenue_cents),
      cplCents: numOrNull(row.cpl_cents),
      cacCents: numOrNull(row.cac_cents),
      roas: numOrNull(row.roas),
      ltvEstimatedCents: numOrNull(row.ltv_estimated_cents),
    })),
    adsets: list(data.adsets).map(child),
    ads: list(data.ads).map(child),
    unmatched: {
      leads: num(unmatched.leads),
      sales: num(unmatched.sales),
      revenueCents: num(unmatched.revenue_cents),
    },
    actions: list(data.actions).map((a) => ({
      id: String(a.id ?? ""),
      objectId: String(a.object_id ?? ""),
      objectName: str(a.object_name),
      action: a.action as MetaAction["action"],
      fromBudgetCents: numOrNull(a.from_budget_cents),
      toBudgetCents: numOrNull(a.to_budget_cents),
      status: a.status as MetaAction["status"],
      requestedAt: String(a.requested_at ?? ""),
      confirmedAt: str(a.confirmed_at),
      errorCode: str(a.error_code),
    })),
  };
}

// ── Recomendações (só sugestões; o dono aprova cada uma) ────────────────────────────────
export type MetaRecommendation = {
  code: "SCALE_UP" | "REDUCE" | "PAUSE" | "WAIT" | "FIX_TRACKING";
  campaignId: string | null;
  text: string;
  /** Pedido sugerido; null = só informação. */
  proposal: { action: "pause" } | { action: "set_daily_budget"; cents: number } | null;
};

export const RECOMMENDATION_RULES = {
  /** Gasto mínimo no período para opinar. */
  minSpendCents: 5_000,
  /** Gasto sem nenhuma venda a partir do qual sugerimos pausar. */
  pauseWithoutSaleCents: 30_000,
  /** LTV:CAC mínimo para sugerir aumentar (3:1, referência de mercado para assinatura). */
  scaleLtvToCac: 3,
  /** Sem LTV: ROAS mínimo para aumentar e máximo para reduzir. */
  scaleRoas: 1.5,
  reduceRoas: 0.5,
  /** Passo padrão de ajuste do orçamento. */
  stepPct: 20,
} as const;

const brl = (cents: number) => formatMoneyCents(cents);

/** Novo orçamento dentro do teto e do aumento máximo por vez. */
export function nextBudget(
  currentCents: number,
  direction: "up" | "down",
  settings: Pick<MetaSettings, "maxDailyBudgetCents" | "maxIncreasePct">,
): number {
  const step = RECOMMENDATION_RULES.stepPct / 100;
  if (direction === "down")
    return Math.max(100, Math.round((currentCents * (1 - step)) / 100) * 100);
  const wanted = Math.round((currentCents * (1 + step)) / 100) * 100;
  const byPct = Math.floor(currentCents * (1 + settings.maxIncreasePct / 100));
  return Math.min(wanted, byPct, settings.maxDailyBudgetCents);
}

export function buildRecommendations(report: MetaAdsReport): MetaRecommendation[] {
  const out: MetaRecommendation[] = [];
  const rules = RECOMMENDATION_RULES;
  for (const c of report.campaigns) {
    if (c.spendCents < rules.minSpendCents) continue;
    const active = c.effectiveStatus === "ACTIVE" || c.status === "ACTIVE";
    const budget = c.dailyBudgetCents;
    if (c.sales === 0) {
      if (c.spendCents >= rules.pauseWithoutSaleCents && active)
        out.push({
          code: "PAUSE",
          campaignId: c.id,
          text:
            `A campanha "${c.name}" gastou ${brl(c.spendCents)} e trouxe ${c.leads} ` +
            `${c.leads === 1 ? "contato" : "contatos"}, mas nenhuma venda. Vale pausar ou trocar o anúncio.`,
          proposal: { action: "pause" },
        });
      else if (c.leads > 0)
        out.push({
          code: "WAIT",
          campaignId: c.id,
          text:
            `A campanha "${c.name}" já trouxe ${c.leads} ${c.leads === 1 ? "contato" : "contatos"} ` +
            `(${c.cplCents === null ? "—" : brl(c.cplCents)} por contato), ainda sem venda. Vale esperar mais uns dias.`,
          proposal: null,
        });
      continue;
    }
    // CAC vem do eva_roas_report (fonte única); sem ele não há o que comparar.
    const cac = c.cacCents;
    if (cac === null) continue;
    const good =
      c.ltvEstimatedCents !== null
        ? c.ltvEstimatedCents >= cac * rules.scaleLtvToCac
        : (c.roas ?? 0) >= rules.scaleRoas;
    const bad =
      c.ltvEstimatedCents !== null ? c.ltvEstimatedCents < cac : (c.roas ?? 0) < rules.reduceRoas;
    const value =
      c.ltvEstimatedCents !== null
        ? `cada cliente deve render ${brl(c.ltvEstimatedCents)}`
        : `o retorno até agora é ${(c.roas ?? 0).toFixed(2)}x o gasto`;
    if (good) {
      const next = budget ? nextBudget(budget, "up", report.settings) : null;
      const canRaise = active && budget !== null && next !== null && next > budget;
      out.push({
        code: "SCALE_UP",
        campaignId: c.id,
        text:
          `A campanha "${c.name}" traz venda a ${brl(cac)} por cliente e ${value}: vale aumentar` +
          (canRaise
            ? ` o orçamento de ${brl(budget)} para ${brl(next)} por dia.`
            : budget !== null && active
              ? `, mas o orçamento já está no limite configurado.`
              : `. O orçamento dela não é diário na campanha: ajuste no conjunto de anúncios.`),
        proposal: canRaise ? { action: "set_daily_budget", cents: next } : null,
      });
    } else if (bad && active) {
      const next = budget ? nextBudget(budget, "down", report.settings) : null;
      out.push({
        code: "REDUCE",
        campaignId: c.id,
        text:
          `A campanha "${c.name}" traz venda a ${brl(cac)} por cliente e ${value}: está saindo caro.` +
          (budget !== null && next !== null && next < budget
            ? ` Vale reduzir o orçamento de ${brl(budget)} para ${brl(next)} por dia.`
            : " Vale reduzir o orçamento ou pausar."),
        proposal:
          budget !== null && next !== null && next < budget
            ? { action: "set_daily_budget", cents: next }
            : { action: "pause" },
      });
    }
  }
  if (report.unmatched.leads > 0)
    out.push({
      code: "FIX_TRACKING",
      campaignId: null,
      text:
        `${report.unmatched.leads} ${report.unmatched.leads === 1 ? "contato veio" : "contatos vieram"} da Meta ` +
        "sem campanha identificada. Confira os parâmetros de URL (UTM) dos anúncios.",
      proposal: null,
    });
  return out;
}

// ── Chamadas ─────────────────────────────────────────────────────────────────────────────
const ERRORS: Record<string, string> = {
  meta_ads_diretoria_required: "Só a Diretoria pode fazer isso.",
  meta_ads_disabled: "A integração com a Meta está desligada.",
  meta_ads_budget_above_limit: "O orçamento passa do limite máximo configurado.",
  meta_ads_budget_step_above_limit: "O aumento passa do máximo permitido de uma vez.",
  meta_ads_budget_too_low: "O orçamento mínimo é R$ 1,00 por dia.",
  meta_ads_budget_not_daily: "Esta campanha não tem orçamento diário (ajuste no conjunto).",
  meta_ads_action_not_pending: "Este pedido já foi tratado.",
  meta_ads_action_expired: "O pedido expirou (30 minutos). Peça de novo.",
  meta_ads_object_not_found: "Campanha não encontrada. Atualize os dados da Meta.",
  meta_token_invalid: "O token da Meta venceu ou foi revogado. Gere outro no Business Manager.",
  meta_permission_missing: "Falta permissão ao System User na Meta.",
  meta_rate_limited: "A Meta pediu uma pausa. Tente de novo em alguns minutos.",
  meta_change_not_confirmed: "A Meta não confirmou a mudança. Confira no Gerenciador de Anúncios.",
  missing_env_meta_ads_access_token: "O segredo META_ADS_ACCESS_TOKEN ainda não foi criado.",
  meta_currency_not_brl: "A conta de anúncios não está em reais (BRL).",
};

export function metaErrorText(code: string | null | undefined): string {
  if (!code) return "Não foi possível concluir.";
  const key = Object.keys(ERRORS).find((k) => code.includes(k));
  return key ? ERRORS[key] : "Não foi possível concluir.";
}

function fail(error: { message?: string } | null): never {
  throw new Error(metaErrorText(error?.message));
}

export async function fetchMetaAdsReport(empresaId: string, start: string, end: string) {
  const { data, error } = await evaRpc("eva_meta_ads_report", {
    p_empresa_id: empresaId,
    p_start: start,
    p_end: end,
  });
  if (error) fail(error);
  return parseMetaAdsReport(data);
}

export async function requestMetaAction(input: {
  empresaId: string;
  objectId: string;
  action: MetaAction["action"];
  dailyBudgetCents?: number;
  reason?: string;
  recommendationCode?: string;
}): Promise<MetaAction> {
  const { data, error } = await evaRpc("eva_meta_ads_action_request", {
    p_empresa_id: input.empresaId,
    p_object_id: input.objectId,
    p_action: input.action,
    p_daily_budget_cents: input.dailyBudgetCents ?? null,
    p_reason: input.reason ?? null,
    p_recommendation_code: input.recommendationCode ?? null,
  });
  if (error) fail(error);
  return parseMetaAdsReport({ actions: [data] }).actions[0];
}

export async function cancelMetaAction(actionId: string) {
  const { error } = await evaRpc("eva_meta_ads_action_cancel", { p_action_id: actionId });
  if (error) fail(error);
}

export async function saveMetaSettings(input: {
  empresaId: string;
  maxDailyBudgetCents: number;
  maxIncreasePct: number;
  adAccountIds?: string[];
}) {
  const { error } = await evaRpc("eva_meta_ads_settings_save", {
    p_empresa_id: input.empresaId,
    p_max_daily_budget_cents: input.maxDailyBudgetCents,
    p_max_increase_pct: input.maxIncreasePct,
    p_ad_account_ids: input.adAccountIds ?? null,
  });
  if (error) fail(error);
}

async function invoke(body: Record<string, unknown>): Promise<Record<string, unknown>> {
  const { data, error } = await supabase.functions.invoke("eva-meta-ads", { body });
  if (error) {
    const context = (error as { context?: Response }).context;
    let code: string | undefined;
    if (context && typeof context.json === "function") {
      const payload = rec(await context.json().catch(() => null));
      code = str(payload.code) ?? str(rec(payload.error).code) ?? undefined;
    }
    throw new Error(metaErrorText(code ?? error.message));
  }
  return rec(data);
}

/** Passo 2: a Diretoria confirma; a Edge aplica na Meta e lê de volta. */
export async function confirmMetaAction(actionId: string) {
  const result = await invoke({ op: "execute", action_id: actionId });
  if (result.result !== "done") throw new Error(metaErrorText(str(result.code)));
  return result;
}

export const syncMetaAds = (empresaId: string) => invoke({ op: "sync", empresa_id: empresaId });
export const connectMetaAds = (empresaId: string) =>
  invoke({ op: "connect", empresa_id: empresaId });

export function describeAction(
  a: Pick<MetaAction, "action" | "fromBudgetCents" | "toBudgetCents">,
) {
  if (a.action === "pause") return "Pausar";
  if (a.action === "activate") return "Ativar";
  return `Orçamento diário ${a.fromBudgetCents === null ? "—" : brl(a.fromBudgetCents)} → ${
    a.toBudgetCents === null ? "—" : brl(a.toBudgetCents)
  }`;
}

export const ACTION_STATUS_LABEL: Record<MetaAction["status"], string> = {
  requested: "Aguardando confirmação",
  executing: "Aplicando na Meta",
  done: "Feito",
  failed: "Falhou",
  cancelled: "Cancelado",
  expired: "Expirou",
};
