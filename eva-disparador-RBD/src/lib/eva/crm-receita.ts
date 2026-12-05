import { evaRpc } from "@/integrations/supabase/rpc";
import { CHANNEL_LABELS, OWNER_KIND_LABELS, type LeadAttribution } from "@/lib/eva/lead-ownership";
import type { Lead, Pipeline, Seller, Stage } from "@/components/crm/types";

/**
 * Números e textos da tela do CRM (pedidos 32 e 33 do dono).
 * Os números do topo vêm de public.eva_crm_funil_resumo (migration 20261027060000); o "ganho no
 * mês" vem do mesmo snapshot do Cockpit (lib/eva/cockpit.ts), para os dois baterem sempre.
 */

export type FunnelSummaryStage = {
  stage_id: string;
  funnel_key: string | null;
  funnel_block: string | null;
  leads: number;
  valor: number;
};

export type FunnelChange = {
  lead_id: string;
  nome: string;
  em: string;
  de: string | null;
  para: string | null;
  quem: string;
};

export type FunnelSummary = {
  /** EMPRESA = Diretoria vê tudo; CARTEIRA = o usuário vê só os leads dele. */
  scope: "EMPRESA" | "CARTEIRA";
  isFunnel: boolean;
  stages: FunnelSummaryStage[];
  negotiation: { leads: number; value: number };
  cohort: number;
  reached: Record<string, number>;
  daysToSale: number | null;
  saleSample: number;
  since: Map<string, string>;
  today: { total: number; items: FunnelChange[] };
};

const num = (value: unknown) => {
  const parsed = Number(value);
  return Number.isFinite(parsed) ? parsed : 0;
};
const rec = (value: unknown): Record<string, unknown> =>
  value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : {};
const list = (value: unknown): Record<string, unknown>[] =>
  Array.isArray(value) ? value.map(rec) : [];
const text = (value: unknown): string | null => (typeof value === "string" ? value : null);

export function parseFunnelSummary(raw: unknown): FunnelSummary {
  const root = rec(raw);
  const negotiation = rec(root.em_negociacao);
  const today = rec(root.hoje);
  const reached = rec(root.alcancaram);
  return {
    scope: root.escopo === "CARTEIRA" ? "CARTEIRA" : "EMPRESA",
    isFunnel: root.funil === true,
    stages: list(root.etapas).map((row) => ({
      stage_id: String(row.stage_id ?? ""),
      funnel_key: text(row.funnel_key),
      funnel_block: text(row.funnel_block),
      leads: num(row.leads),
      valor: num(row.valor),
    })),
    negotiation: { leads: num(negotiation.leads), value: num(negotiation.valor) },
    cohort: num(root.coorte),
    reached: Object.fromEntries(Object.entries(reached).map(([key, value]) => [key, num(value)])),
    daysToSale: root.dias_ate_venda == null ? null : num(root.dias_ate_venda),
    saleSample: num(root.amostra_venda),
    since: new Map(
      Object.entries(rec(root.desde)).filter(
        (entry): entry is [string, string] => typeof entry[1] === "string",
      ),
    ),
    today: {
      total: num(today.total),
      items: list(today.itens).map((row) => ({
        lead_id: String(row.lead_id ?? ""),
        nome: String(row.nome ?? ""),
        em: String(row.em ?? ""),
        de: text(row.de),
        para: text(row.para),
        quem: String(row.quem ?? "Eva"),
      })),
    },
  };
}

/** null = função ainda não publicada neste banco (a tela mostra só o que já tem). */
export async function fetchFunnelSummary(pipelineId: string, leadIds: string[]) {
  const { data, error } = await evaRpc("eva_crm_funil_resumo", {
    p_pipeline: pipelineId,
    p_lead_ids: leadIds.length ? leadIds.slice(0, 2000) : null,
  });
  if (error) {
    if (error.code === "PGRST202" || /could not find the function/i.test(error.message ?? "")) {
      return null;
    }
    throw new Error("Não foi possível carregar os números do funil.");
  }
  return parseFunnelSummary(data);
}

// ── Totais da coluna (quantidade e valor), sempre da mesma lista que a tela mostra ──────────

export type StageTotal = { count: number; value: number };

export function stageTotals(leads: ReadonlyArray<Pick<Lead, "stage_id" | "value">>) {
  const totals = new Map<string, StageTotal>();
  for (const lead of leads) {
    const current = totals.get(lead.stage_id) ?? { count: 0, value: 0 };
    current.count += 1;
    current.value += lead.value ?? 0;
    totals.set(lead.stage_id, current);
  }
  return totals;
}

// ── Conversão ──────────────────────────────────────────────────────────────────────────────

const CONVERSION_STEPS: ReadonlyArray<{ key: string; label: string }> = [
  { key: "EM_CONTATO", label: "Em contato" },
  { key: "QUALIFICADO", label: "Qualificado" },
  { key: "PROPOSTA", label: "Proposta enviada" },
  { key: "AGUARDANDO_PAGAMENTO", label: "Aguardando pagamento" },
  { key: "CLIENTE_ATIVO", label: "Cliente ativo" },
];

/** Dos leads que foram trabalhados, quantos % chegaram a cada etapa. */
export function conversionByStage(summary: Pick<FunnelSummary, "cohort" | "reached">) {
  if (summary.cohort <= 0) return [];
  return CONVERSION_STEPS.map(({ key, label }) => ({
    key,
    label,
    count: summary.reached[key] ?? 0,
    percent: Math.min(100, Math.round(((summary.reached[key] ?? 0) / summary.cohort) * 100)),
  }));
}

export function overallConversion(summary: Pick<FunnelSummary, "cohort" | "reached">) {
  if (summary.cohort <= 0) return null;
  return Math.round(((summary.reached.CLIENTE_ATIVO ?? 0) / summary.cohort) * 100);
}

// ── Textos ─────────────────────────────────────────────────────────────────────────────────

export const moneyBRL = new Intl.NumberFormat("pt-BR", { style: "currency", currency: "BRL" });
export const moneyBRLShort = new Intl.NumberFormat("pt-BR", {
  style: "currency",
  currency: "BRL",
  maximumFractionDigits: 0,
});

export function centsToBRL(cents: number) {
  return moneyBRL.format(cents / 100);
}

/** "agora", "12 min", "3 h", "5 dias", "2 meses". Vazio quando a data não existe. */
export function timeInStage(since: string | null | undefined, now: number = Date.now()) {
  if (!since) return "";
  const at = Date.parse(since);
  if (!Number.isFinite(at)) return "";
  const minutes = Math.max(0, Math.floor((now - at) / 60_000));
  if (minutes < 1) return "agora";
  if (minutes < 60) return `${minutes} min`;
  const hours = Math.floor(minutes / 60);
  if (hours < 24) return `${hours} h`;
  const days = Math.floor(hours / 24);
  if (days < 60) return days === 1 ? "1 dia" : `${days} dias`;
  const months = Math.floor(days / 30);
  return months === 1 ? "1 mês" : `${months} meses`;
}

export function formatDays(days: number | null) {
  if (days === null) return "—";
  if (days < 1) return "menos de 1 dia";
  const rounded = Math.round(days * 10) / 10;
  const label = rounded.toLocaleString("pt-BR", { maximumFractionDigits: 1 });
  return rounded === 1 ? "1 dia" : `${label} dias`;
}

const UNACCENTED_STAGES: Record<string, string> = {
  qualificacao: "Qualificação",
  negociacao: "Negociação",
  conversao: "Conversão",
  "pos-venda": "Pós-venda",
  "pos venda": "Pós-venda",
  fechamento: "Fechamento",
  "em negociacao": "Em negociação",
  descartado: "Descartado",
  degustacao: "Degustação",
};

/** Nome de etapa com acento (colunas antigas gravadas sem acento). */
export function displayStageName(name: string) {
  return UNACCENTED_STAGES[name.trim().toLocaleLowerCase("pt-BR")] ?? name;
}

/** Quem cuida do lead: o vendedor, ou a Eva quando não há vendedor. */
export function responsibleLabel(
  lead: Pick<Lead, "assigned_seller_id">,
  sellers: ReadonlyMap<string, Pick<Seller, "name" | "email">>,
) {
  if (!lead.assigned_seller_id) return "Eva";
  const seller = sellers.get(lead.assigned_seller_id);
  return seller?.name?.trim() || seller?.email || "Vendedor";
}

/** Produto do lead = produto do pipeline ("Comercial MobiMedical" -> "MobiMedical"). */
export function productLabel(pipeline: Pick<Pipeline, "name"> | undefined) {
  if (!pipeline) return "";
  return pipeline.name.replace(/^comercial\s+/i, "").trim();
}

function humanizeCode(value: string) {
  const known = CHANNEL_LABELS[value as keyof typeof CHANNEL_LABELS];
  if (known) return known;
  if (!/^[A-Z0-9_]+$/.test(value)) return value;
  const words = value.toLocaleLowerCase("pt-BR").split("_").filter(Boolean);
  if (!words.length) return value;
  const sentence = words.join(" ");
  return sentence.charAt(0).toLocaleUpperCase("pt-BR") + sentence.slice(1);
}

/** Canal em texto simples: IMPORTACAO_LSX vira "Importação LSX". */
export function simpleChannel(attribution: LeadAttribution | null) {
  if (!attribution) return "—";
  const channel = CHANNEL_LABELS[attribution.channel] ?? humanizeCode(attribution.channel);
  const campaign = attribution.utm_campaign ? humanizeCode(attribution.utm_campaign) : "";
  return campaign && campaign !== channel ? `${channel} · ${campaign}` : channel;
}

/** Dono em texto simples. Canal próprio da Eva, sem comissão, vira só "Direto". */
export function simpleOwner(attribution: LeadAttribution | null) {
  if (!attribution) return { title: "—", detail: "" };
  if (attribution.owner_kind === "EVA_INTERNO" && !attribution.generates_commission) {
    return { title: "Direto", detail: "" };
  }
  const kind = OWNER_KIND_LABELS[attribution.owner_kind] ?? attribution.owner_kind;
  const title =
    attribution.owner_kind === "EVA_INTERNO"
      ? "Direto"
      : attribution.owner_label
        ? `${kind}: ${attribution.owner_label}`
        : kind;
  return { title, detail: attribution.generates_commission ? "Gera comissão" : "" };
}

export type StatusTone = "neutral" | "info" | "success" | "warning" | "danger";

const BLOCK_TONE: Record<string, StatusTone> = {
  VENDA: "info",
  CLIENTES: "success",
  ENCERRADOS: "neutral",
};

/** Tom do selo de status: o do bloco do funil, ajustado por etapa. */
export function stageTone(
  stage: Pick<Stage, "funnel_key" | "funnel_block"> | undefined,
): StatusTone {
  if (!stage) return "neutral";
  switch (stage.funnel_key) {
    case "CANCELADO":
      return "danger";
    case "EM_ATRASO":
    case "SUSPENSO":
    case "AGUARDANDO_PAGAMENTO":
      return "warning";
    default:
      return BLOCK_TONE[stage.funnel_block ?? ""] ?? "neutral";
  }
}

// ── Período (filtro) ───────────────────────────────────────────────────────────────────────

export type PeriodKey = "all" | "today" | "7d" | "30d" | "month";

export const PERIOD_OPTIONS: ReadonlyArray<{ key: PeriodKey; label: string }> = [
  { key: "all", label: "Todo o período" },
  { key: "today", label: "Hoje" },
  { key: "7d", label: "Últimos 7 dias" },
  { key: "30d", label: "Últimos 30 dias" },
  { key: "month", label: "Este mês" },
];

export function periodStart(key: PeriodKey, now: Date = new Date()) {
  if (key === "all") return null;
  const start = new Date(now);
  start.setHours(0, 0, 0, 0);
  if (key === "7d") start.setDate(start.getDate() - 6);
  if (key === "30d") start.setDate(start.getDate() - 29);
  if (key === "month") start.setDate(1);
  return start.getTime();
}

export function matchesPeriod(createdAt: string, key: PeriodKey, now: Date = new Date()) {
  const start = periodStart(key, now);
  if (start === null) return true;
  const at = Date.parse(createdAt);
  return Number.isFinite(at) && at >= start;
}
