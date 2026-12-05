// Frente 9: logica pura da analise semanal de conversas (sem rede, sem banco).
// Precos em micro-dolares por token (= US$ por milhao). gpt-6-luna: US$0,10 entrada, US$0,50 saida.
export const MODEL_PRICES_MICRO_USD_PER_TOKEN: Record<string, { in: number; out: number }> = {
  "gpt-6-luna": { in: 0.1, out: 0.5 },
  "gpt-6.1-terra": { in: 1, out: 5 },
  "gpt-6.1-sol": { in: 2, out: 10 },
  "gpt-4o-mini": { in: 0.15, out: 0.6 },
};
export const DEFAULT_PRICED_MODEL = "gpt-6-luna";
export const INSIGHT_COST_IN_MICRO_USD_PER_TOKEN =
  MODEL_PRICES_MICRO_USD_PER_TOKEN[DEFAULT_PRICED_MODEL].in;
export const INSIGHT_COST_OUT_MICRO_USD_PER_TOKEN =
  MODEL_PRICES_MICRO_USD_PER_TOKEN[DEFAULT_PRICED_MODEL].out;
export const DEFAULT_COST_CAP_MICRO_USD = 500_000; // US$0,50 por execucao
export const MAX_COST_CAP_MICRO_USD = 2_000_000; // teto duro: US$2,00
export const MAX_OUTPUT_TOKENS = 300;
export const MAX_TRANSCRIPT_CHARS = 6000;

export type Evaluation = {
  main_objection: string | null;
  loss_reason: string | null;
  quality_score: number | null;
  stuck_stage: string | null;
  summary: string | null;
};

export type EvaluatedRow = Evaluation & { outcome: "won" | "lost" };

export function costMicroUsd(tokensIn: number, tokensOut: number, model?: string | null): number {
  // Modelo desconhecido: cobra pelo mais caro da tabela (nunca subestima o teto de custo).
  const price =
    (model && MODEL_PRICES_MICRO_USD_PER_TOKEN[model]) ||
    (model ? { in: 10, out: 50 } : MODEL_PRICES_MICRO_USD_PER_TOKEN[DEFAULT_PRICED_MODEL]);
  return Math.ceil(Math.max(0, tokensIn) * price.in + Math.max(0, tokensOut) * price.out);
}

/** Teto efetivo: pedido do chamador limitado ao teto duro; invalido cai no padrao. */
export function resolveCostCap(requested: unknown): number {
  const n = typeof requested === "number" ? requested : Number.NaN;
  if (!Number.isFinite(n) || n <= 0) return DEFAULT_COST_CAP_MICRO_USD;
  return Math.min(Math.floor(n), MAX_COST_CAP_MICRO_USD);
}

/** Pior caso de uma chamada (entrada estimada por caracteres, saida no maximo). */
export function worstCaseCallCost(promptChars: number): number {
  return costMicroUsd(Math.ceil(promptChars / 3) + 50, MAX_OUTPUT_TOKENS, "gpt-6.1-terra");
}

export function buildTranscript(messages: Array<{ role: string; content: string | null }>): string {
  const lines = messages
    .filter((m) => (m.content ?? "").trim().length > 0)
    .map((m) => `${m.role === "assistant" ? "Eva" : "Cliente"}: ${(m.content ?? "").trim()}`);
  let text = lines.join("\n");
  if (text.length > MAX_TRANSCRIPT_CHARS) text = text.slice(text.length - MAX_TRANSCRIPT_CHARS);
  return text;
}

function clip(value: unknown, max: number): string | null {
  if (typeof value !== "string") return null;
  const v = value.replace(/\s+/g, " ").trim();
  return v ? v.slice(0, max) : null;
}

export function parseEvaluation(raw: string | null | undefined): Evaluation | null {
  if (!raw) return null;
  let obj: unknown;
  try {
    obj = JSON.parse(raw);
  } catch {
    return null;
  }
  if (!obj || typeof obj !== "object") return null;
  const o = obj as Record<string, unknown>;
  const score = typeof o.quality_score === "number" ? Math.round(o.quality_score) : null;
  return {
    main_objection: clip(o.main_objection, 200),
    loss_reason: clip(o.loss_reason, 200),
    quality_score: score !== null && score >= 1 && score <= 5 ? score : null,
    stuck_stage: clip(o.stuck_stage, 100),
    summary: clip(o.summary, 600),
  };
}

export function normalizeReason(reason: string): string {
  return reason
    .normalize("NFD")
    .replace(/[̀-ͯ]/g, "")
    .toLowerCase()
    .replace(/[^a-z0-9 ]+/g, " ")
    .replace(/\s+/g, " ")
    .trim();
}

export type LossReasonCount = { reason: string; count: number; share: number };

/** Os N principais motivos de perda entre as conversas perdidas avaliadas. */
export function topLossReasons(rows: EvaluatedRow[], limit = 5): LossReasonCount[] {
  const lost = rows.filter((r) => r.outcome === "lost");
  const buckets = new Map<string, { reason: string; count: number }>();
  for (const r of lost) {
    const reason = r.loss_reason ?? r.main_objection;
    if (!reason) continue;
    const key = normalizeReason(reason);
    if (!key) continue;
    const b = buckets.get(key);
    if (b) b.count += 1;
    else buckets.set(key, { reason, count: 1 });
  }
  return [...buckets.values()]
    .sort((a, b) => b.count - a.count || a.reason.localeCompare(b.reason))
    .slice(0, limit)
    .map((b) => ({ ...b, share: lost.length ? Math.round((b.count / lost.length) * 100) : 0 }));
}

export type Suggestion = { kind: "prompt" | "template"; title: string; suggestion: string };

export function parseSuggestions(raw: string | null | undefined): Suggestion[] {
  if (!raw) return [];
  let obj: unknown;
  try {
    obj = JSON.parse(raw);
  } catch {
    return [];
  }
  const list = (obj as { suggestions?: unknown })?.suggestions;
  if (!Array.isArray(list)) return [];
  const out: Suggestion[] = [];
  for (const item of list) {
    const i = item as Record<string, unknown>;
    const kind = i?.kind === "template" ? "template" : i?.kind === "prompt" ? "prompt" : null;
    const title = clip(i?.title, 200);
    const suggestion = clip(i?.suggestion, 2000);
    if (kind && title && suggestion) out.push({ kind, title, suggestion });
    if (out.length >= 6) break;
  }
  return out;
}

export function buildReport(input: {
  rows: EvaluatedRow[];
  sampled: number;
  costMicroUsd: number;
  capped: boolean;
}) {
  const lost = input.rows.filter((r) => r.outcome === "lost").length;
  const won = input.rows.length - lost;
  const scored = input.rows.filter((r) => r.quality_score !== null);
  const avg = scored.length
    ? Math.round((scored.reduce((s, r) => s + (r.quality_score ?? 0), 0) / scored.length) * 10) / 10
    : null;
  return {
    sampled: input.sampled,
    evaluated: input.rows.length,
    won,
    lost,
    average_quality: avg,
    top_loss_reasons: topLossReasons(input.rows, 5),
    cost_micro_usd: input.costMicroUsd,
    capped_by_cost: input.capped,
  };
}
