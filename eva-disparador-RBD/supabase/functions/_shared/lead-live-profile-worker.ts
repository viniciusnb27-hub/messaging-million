// F4b: worker do perfil vivo. Pega mensagens da fila (o banco só entrega com a flag
// eva.lead_live_profile_ai ligada), pergunta à IA econômica e grava pelo banco. Não envia nada.

import { loadLlmEconomyContext, recordLlmUsage } from "./llm-economy-store.ts";
import {
  inferLeadProfile,
  parseProfileContext,
  skipReason,
  toDbPatch,
  type ProfileLlmDeps,
} from "./lead-live-profile.ts";

export type LeadProfileWorkerService = {
  rpc(
    name: string,
    parameters: Record<string, unknown>,
  ): PromiseLike<{ data: unknown; error: unknown }>;
};

export type LeadProfileWorkerReceipt = {
  claimed: number;
  aiCalls: number;
  updated: number;
  skipped: number;
  failed: number;
  escalated: number;
  messagesSent: 0;
};

const DEFAULT_LIMIT = 25;

export async function runLeadProfileWorker(
  service: LeadProfileWorkerService,
  llm: ProfileLlmDeps | null,
  options: { limit?: number; budgetMs?: number; now?: () => number } = {},
): Promise<LeadProfileWorkerReceipt> {
  const now = options.now ?? Date.now;
  const deadline = now() + (options.budgetMs ?? 45_000);
  const receipt: LeadProfileWorkerReceipt = {
    claimed: 0,
    aiCalls: 0,
    updated: 0,
    skipped: 0,
    failed: 0,
    escalated: 0,
    messagesSent: 0,
  };
  // Sem chave não há chamada: nem reivindica a fila (não gasta tentativas).
  if (!llm?.apiKey) return receipt;

  const claimed = await service.rpc("eva_lead_profile_ai_claim", {
    p_limit: options.limit ?? DEFAULT_LIMIT,
  });
  if (claimed.error || !Array.isArray(claimed.data)) throw new Error("lead_profile_worker_claim");
  const rows = claimed.data as Array<{ queue_id: number; lead_id: string }>;
  receipt.claimed = rows.length;

  const settle = (row: { queue_id: number; lead_id: string }, args: Record<string, unknown>) =>
    service.rpc("eva_lead_profile_ai_apply", {
      p_queue_id: row.queue_id,
      p_lead_id: row.lead_id,
      p_patch: null,
      p_skip_reason: null,
      p_error: null,
      ...args,
    });

  for (const row of rows) {
    if (now() > deadline) {
      // Tempo acabou: devolve à fila sem queimar tentativa útil.
      await settle(row, { p_error: "budget" });
      continue;
    }
    try {
      const ctxRes = await service.rpc("eva_lead_profile_ai_context", { p_queue_id: row.queue_id });
      const ctx = ctxRes.error ? null : parseProfileContext(ctxRes.data);
      if (!ctx) {
        await settle(row, { p_skip_reason: "disabled" });
        receipt.skipped += 1;
        continue;
      }
      const skip = skipReason(ctx);
      if (skip) {
        await settle(row, { p_skip_reason: skip });
        receipt.skipped += 1;
        continue;
      }
      receipt.aiCalls += 1;
      const result = await inferLeadProfile(ctx, llm);
      if (!result) {
        await settle(row, { p_error: "invalid_response" });
        receipt.failed += 1;
        continue;
      }
      const applied = await settle(row, { p_patch: toDbPatch(result.profile, ctx) });
      if (applied.error) throw new Error("apply");
      receipt.updated += 1;
      if (result.escalated) receipt.escalated += 1;
      const economy = await loadLlmEconomyContext(service, ctx.empresaId, ctx.conversationId);
      await recordLlmUsage(service, economy, {
        empresaId: ctx.empresaId,
        conversationId: ctx.conversationId,
        purpose: "extractor",
        outcome: "ok",
        provider: "openai",
        model: result.model,
        ...result.usage,
        latencyMs: result.latencyMs,
        economies: result.escalated ? ["perfil_vivo", "escalado"] : ["perfil_vivo"],
      });
    } catch {
      await settle(row, { p_error: "exception" });
      receipt.failed += 1;
    }
  }
  return receipt;
}
