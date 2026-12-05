import type { SupabaseClient } from "@supabase/supabase-js";
import type { DispatchAuthorityRuntimeConfig } from "../dispatch-authority-config";
import type { ClaimedEvaJob, EvaJobOutcome } from "../types";
import { createBlastContactHandler } from "./blast-contact";

type RpcInvoker = (
  name: string,
  args?: Record<string, unknown>,
) => PromiseLike<{ data: unknown; error: { message?: string } | null }>;

export function createFencedBlastContactHandler(input: {
  db: SupabaseClient;
  sendQueue: (
    queueName: string,
    message: ClaimedEvaJob["message"],
    delaySeconds?: number,
  ) => Promise<void>;
  outboundMessagesEnabled: boolean;
  dispatchAuthority: DispatchAuthorityRuntimeConfig;
}) {
  const inner = createBlastContactHandler({
    db: input.db,
    sendQueue: input.sendQueue,
    outboundMessagesEnabled: input.outboundMessagesEnabled,
  });

  return async function handleFencedBlastContact(
    job: ClaimedEvaJob,
    signal: AbortSignal,
  ): Promise<EvaJobOutcome> {
    if (!input.outboundMessagesEnabled) return inner(job, signal);

    if (
      !input.dispatchAuthority.enabled ||
      !input.dispatchAuthority.consumerKey ||
      input.dispatchAuthority.generation === null
    ) {
      return {
        kind: "retry",
        delaySeconds: 300,
        safeError: "Autoridade de dispatch não configurada para o worker.",
      };
    }

    const { data: contact, error } = await input.db
      .from("blast_contacts")
      .select("campaign_id,blast_campaigns!inner(empresa_id)")
      .eq("id", job.message.aggregate_id)
      .maybeSingle();
    if (error || !contact) {
      return {
        kind: "retry",
        delaySeconds: 30,
        safeError: "Não foi possível resolver a autoridade do disparo.",
      };
    }

    const campaign = Array.isArray((contact as any).blast_campaigns)
      ? (contact as any).blast_campaigns[0]
      : (contact as any).blast_campaigns;
    const empresaId = String(campaign?.empresa_id ?? "");
    if (!empresaId) {
      return {
        kind: "dead_letter",
        safeError: "Campanha sem empresa para autoridade de dispatch.",
      };
    }

    const rpc = input.db.rpc.bind(input.db) as unknown as RpcInvoker;
    const { error: authorityError } = await rpc("eva_dispatch_assert_authority", {
      p_empresa_id: empresaId,
      p_channel: "whatsapp",
      p_consumer_key: input.dispatchAuthority.consumerKey,
      p_generation: input.dispatchAuthority.generation,
    });
    if (authorityError) {
      return {
        kind: "retry",
        delaySeconds: 300,
        safeError: "Fence de autoridade de dispatch rejeitou o worker.",
      };
    }

    return inner(job, signal);
  };
}
