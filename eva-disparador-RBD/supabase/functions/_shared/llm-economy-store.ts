// Frente 2: I/O da medição e da memória resumida. Tudo fail-open: um erro
// aqui nunca impede a resposta ao cliente, só volta ao comportamento antigo.

import { withEconomyModelFallback } from "./openai-economy.ts";
import { fetchRedactedLlmPayload } from "./clinic-llm-boundary.ts";
import { redactCpfCandidatesForModel } from "./clinic-whatsapp-video-session.ts";
import {
  buildSummaryRequest,
  EMPTY_ECONOMY_CONTEXT,
  extractUsage,
  type LlmEconomyContext,
  parseEconomyContext,
  type TimedMessage,
} from "./llm-economy.ts";
import { getPlatformLlmKey, PLATFORM_LLM_ENDPOINT, PLATFORM_LLM_MODEL } from "./platformLlm.ts";
import { logEvent } from "./request-security.ts";

// deno-lint-ignore no-explicit-any
type SupabaseLike = { rpc: (fn: string, args: Record<string, unknown>) => any };

export type LlmUsageRecord = {
  empresaId: string | null;
  conversationId: string | null;
  agentId?: string | null;
  deviceId?: string | null;
  jobId?: string | null;
  incomingMessageId?: string | null;
  purpose: "reply" | "memory_summary" | "extractor";
  outcome: "ok" | "error" | "empty" | "rule_reply" | "rule_skip" | "merged_into_newer";
  provider?: string | null;
  model?: string | null;
  inputTokens?: number;
  cachedInputTokens?: number;
  outputTokens?: number;
  latencyMs?: number | null;
  economies?: string[];
};

export async function loadLlmEconomyContext(
  supabase: SupabaseLike,
  empresaId: string | null,
  conversationId: string | null,
): Promise<LlmEconomyContext> {
  if (!empresaId) return EMPTY_ECONOMY_CONTEXT;
  try {
    const { data, error } = await supabase.rpc("eva_llm_economy_context", {
      p_empresa_id: empresaId,
      p_conversation_id: conversationId,
    });
    // PGRST202: a Function publicada antes da migration segue como antes.
    if (error) return EMPTY_ECONOMY_CONTEXT;
    return parseEconomyContext(data);
  } catch {
    return EMPTY_ECONOMY_CONTEXT;
  }
}

/** Grava o uso só com eva.llm_medicao ligada (o banco confere de novo). */
export async function recordLlmUsage(
  supabase: SupabaseLike,
  context: LlmEconomyContext,
  usage: LlmUsageRecord,
): Promise<void> {
  if (!context.flags.medicao || !usage.empresaId) return;
  try {
    const { data, error } = await supabase.rpc("eva_llm_usage_record", { p_usage: usage });
    if (error) {
      logEvent("llm_usage_record_failed", { code: error.code ?? "unknown" });
    } else if (data?.capAlertOpened === true) {
      logEvent("llm_token_cap_exceeded", { conversation_id: usage.conversationId });
    }
  } catch {
    logEvent("llm_usage_record_failed", { code: "exception" });
  }
}

/**
 * Atualiza o resumo do cliente com o modelo econômico da plataforma.
 * Devolve o novo resumo ou null (sem chave, erro ou resposta vazia).
 */
export async function refreshConversationMemory(
  supabase: SupabaseLike,
  context: LlmEconomyContext,
  input: Omit<LlmUsageRecord, "purpose" | "outcome"> & {
    empresaId: string;
    conversationId: string;
    previousSummary: string | null;
    pending: TimedMessage[];
  },
  fetcher: typeof fetch = fetch,
): Promise<string | null> {
  const key = getPlatformLlmKey();
  if (!key || input.pending.length === 0) return null;
  const lastAt = [...input.pending].reverse().find((m) => m.created_at)?.created_at;
  if (!lastAt) return null;
  const startedAt = Date.now();
  const { previousSummary, pending, ...usageBase } = input;
  try {
    const messages = buildSummaryRequest(previousSummary, pending).map((m) => ({
      role: m.role,
      content: redactCpfCandidatesForModel(m.content),
    }));
    const res = await fetchRedactedLlmPayload(
      withEconomyModelFallback(fetcher),
      PLATFORM_LLM_ENDPOINT,
      {
        method: "POST",
        headers: { Authorization: `Bearer ${key}`, "Content-Type": "application/json" },
      },
      { model: PLATFORM_LLM_MODEL, messages, max_tokens: 300, temperature: 0.2 },
    );
    if (!res.ok) {
      await res.body?.cancel();
      logEvent("conversation_memory_summary_failed", { status: res.status });
      return null;
    }
    const data = await res.json();
    const summary = String(data?.choices?.[0]?.message?.content ?? "").trim();
    await recordLlmUsage(supabase, context, {
      ...usageBase,
      purpose: "memory_summary",
      outcome: summary ? "ok" : "empty",
      provider: "openai",
      model: PLATFORM_LLM_MODEL,
      ...extractUsage(data),
      latencyMs: Date.now() - startedAt,
      economies: ["memoria_resumida"],
    });
    if (!summary) return null;
    const safeSummary = redactCpfCandidatesForModel(summary).slice(0, 4000);
    const { error } = await supabase.rpc("eva_conversation_memory_save", {
      p_empresa_id: input.empresaId,
      p_conversation_id: input.conversationId,
      p_summary: safeSummary,
      p_summarized_until: lastAt,
      p_summarized_messages:
        (context.memory?.summarizedMessages ?? 0) + pending.filter((m) => m.content).length,
    });
    if (error) logEvent("conversation_memory_save_failed", { code: error.code ?? "unknown" });
    return safeSummary;
  } catch (error) {
    logEvent("conversation_memory_summary_failed", {
      error_type: error instanceof Error ? error.name : "unknown",
    });
    return null;
  }
}
