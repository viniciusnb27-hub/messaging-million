import type { SupabaseClient } from "@supabase/supabase-js";
import type { ClaimedEvaJob, EvaJobOutcome } from "../types";

type RpcResult = { data: unknown; error: { message?: string } | null };
type RpcInvoker = (name: string, args?: Record<string, unknown>) => PromiseLike<RpcResult>;

type EffectStatus = {
  status: "started" | "confirmed" | "rejected" | "unknown";
  attemptKey?: string;
  providerMessageId?: string | null;
  safeError?: string | null;
  startedAt?: string | null;
};

type ReconcileContact = {
  id: string;
  campaign_id: string;
  status: string;
  provider_message_id: string | null;
  sent_device_id: string | null;
  error_message: string | null;
  queued_at: string | null;
  queue_message_id: number | null;
  queue_lane: string | null;
  claimed_at: string | null;
  claim_token: string | null;
};

async function rpc<T>(db: SupabaseClient, name: string, args: Record<string, unknown>) {
  const invoke = db.rpc.bind(db) as unknown as RpcInvoker;
  const { data, error } = await invoke(name, args);
  if (error) throw new Error(error.message || `rpc_failed:${name}`);
  return data as T;
}

function hasActiveClaim(contact: ReconcileContact) {
  if (contact.status !== "processing") return false;
  if (!contact.claimed_at) return true;
  const claimedAt = new Date(contact.claimed_at).getTime();
  if (!Number.isFinite(claimedAt)) return true;
  return claimedAt > Date.now() - 10 * 60 * 1000;
}

function guardObservedContact(query: any, contact: ReconcileContact) {
  let guarded = query.eq("id", contact.id).eq("status", contact.status);
  guarded =
    contact.queue_message_id === null
      ? guarded.is("queue_message_id", null)
      : guarded.eq("queue_message_id", contact.queue_message_id);
  guarded = contact.claim_token
    ? guarded.eq("claim_token", contact.claim_token)
    : guarded.is("claim_token", null);
  return contact.claimed_at
    ? guarded.eq("claimed_at", contact.claimed_at)
    : guarded.is("claimed_at", null);
}

async function updateObservedContact(
  db: SupabaseClient,
  contact: ReconcileContact,
  patch: Record<string, unknown>,
) {
  const { data, error } = await guardObservedContact(
    db.from("blast_contacts").update(patch),
    contact,
  )
    .select("id")
    .maybeSingle();
  if (error) throw error;
  return Boolean(data);
}

export function createReconcileDeliveryHandler(input: { db: SupabaseClient }) {
  return async function reconcileDelivery(job: ClaimedEvaJob): Promise<EvaJobOutcome> {
    const contactId = job.message.aggregate_id;
    const { data: contact, error: contactError } = await input.db
      .from("blast_contacts")
      .select(
        "id,campaign_id,status,provider_message_id,sent_device_id,error_message,queued_at,queue_message_id,queue_lane,claimed_at,claim_token",
      )
      .eq("id", contactId)
      .maybeSingle();
    if (contactError) {
      return {
        kind: "retry",
        delaySeconds: 60,
        safeError: "Falha ao carregar contato para reconciliação.",
      };
    }
    const observedContact = contact as ReconcileContact | null;
    if (!observedContact) return { kind: "ack" };
    if (hasActiveClaim(observedContact)) return { kind: "ack" };

    const { data: campaign, error: campaignError } = await input.db
      .from("blast_campaigns")
      .select("id,empresa_id,status,interval_seconds")
      .eq("id", observedContact.campaign_id)
      .maybeSingle();
    if (campaignError || !campaign) {
      return {
        kind: "retry",
        delaySeconds: 60,
        safeError: "Campanha indisponível para reconciliação.",
      };
    }

    const { data: confirmedAttempt, error: attemptError } = await input.db
      .from("blast_delivery_attempts")
      .select("provider_message_id,device_id,created_at")
      .eq("contact_id", observedContact.id)
      .eq("outcome", "confirmed")
      .order("created_at", { ascending: false })
      .limit(1)
      .maybeSingle();
    if (attemptError) {
      return { kind: "retry", delaySeconds: 60, safeError: "Falha ao ler tentativa confirmada." };
    }

    let effect: EffectStatus | null = null;
    try {
      effect = await rpc<EffectStatus | null>(input.db, "eva_external_effect_status", {
        p_effect_type: "whatsapp_blast",
        p_aggregate_id: observedContact.id,
        p_empresa_id: campaign.empresa_id,
      });
    } catch {
      return { kind: "retry", delaySeconds: 60, safeError: "Falha ao ler effect lock." };
    }

    const confirmed = Boolean(confirmedAttempt || effect?.status === "confirmed");
    if (confirmed) {
      const providerMessageId =
        confirmedAttempt?.provider_message_id ??
        effect?.providerMessageId ??
        observedContact.provider_message_id;
      const deviceId = confirmedAttempt?.device_id ?? observedContact.sent_device_id;
      const { count: conversationCount, error: conversationError } = await input.db
        .from("conversations")
        .select("id", { count: "exact", head: true })
        .eq("blast_contact_id", observedContact.id);
      if (conversationError) {
        return {
          kind: "retry",
          delaySeconds: 60,
          safeError: "Falha ao validar sincronização da conversa.",
        };
      }

      let updated: boolean;
      try {
        updated = await updateObservedContact(input.db, observedContact, {
          status: "sent",
          sent_at: new Date().toISOString(),
          sent_device_id: deviceId,
          provider_message_id: providerMessageId,
          error_message:
            (conversationCount ?? 0) > 0
              ? null
              : "Provider confirmado; conversa/mensagem ainda requer reparo interno.",
          queued_at: null,
          queue_message_id: null,
          queue_lane: null,
          claimed_at: null,
          claim_token: null,
          next_attempt_at: null,
        });
      } catch {
        return {
          kind: "retry",
          delaySeconds: 60,
          safeError: "Falha ao concluir contato confirmado.",
        };
      }
      if (!updated) return { kind: "ack" };

      await rpc(input.db, "eva_blast_schedule_next_contact", {
        p_campaign_id: campaign.id,
        p_delay_seconds: Math.max(5, Number(campaign.interval_seconds || 0)),
      });
      await rpc(input.db, "eva_blast_reconcile_campaign", { p_campaign_id: campaign.id });
      return { kind: "ack" };
    }

    if (effect?.status === "rejected") {
      if (observedContact.status === "delivery_unknown") {
        let updated: boolean;
        try {
          updated = await updateObservedContact(input.db, observedContact, {
            status: "pending",
            error_message:
              effect.safeError ||
              "Tentativa rejeitada sem efeito externo; contato pode ser reprocessado.",
            queued_at: null,
            queue_message_id: null,
            queue_lane: null,
            claimed_at: null,
            claim_token: null,
            next_attempt_at: new Date().toISOString(),
          });
        } catch {
          return {
            kind: "retry",
            delaySeconds: 60,
            safeError: "Falha ao liberar contato rejeitado.",
          };
        }
        if (!updated) return { kind: "ack" };
      } else return { kind: "ack" };
      await rpc(input.db, "eva_blast_reconcile_campaign", { p_campaign_id: campaign.id });
      return { kind: "ack" };
    }

    // A started or explicitly unknown effect is never resent by reconciliation.
    // Keep the campaign paused for human/provider reconciliation rather than guessing.
    const uncertainty =
      effect?.safeError ||
      (effect?.status === "started"
        ? "Tentativa externa iniciou, mas não existe confirmação segura. Reenvio bloqueado."
        : "Entrega sem confirmação segura. Reenvio bloqueado.");
    let updated: boolean;
    try {
      updated = await updateObservedContact(input.db, observedContact, {
        status: "delivery_unknown",
        error_message: uncertainty,
        queued_at: null,
        queue_message_id: null,
        queue_lane: null,
        claimed_at: null,
        claim_token: null,
        next_attempt_at: null,
      });
    } catch {
      return { kind: "retry", delaySeconds: 60, safeError: "Falha ao persistir delivery_unknown." };
    }
    if (!updated) return { kind: "ack" };
    // Sem a pausa gravada a campanha seguiria enviando com uma entrega incerta: tenta de novo.
    const { error: pauseError } = await input.db
      .from("blast_campaigns")
      .update({ status: "paused", error_message: uncertainty })
      .eq("id", campaign.id);
    if (pauseError) {
      return { kind: "retry", delaySeconds: 60, safeError: "Falha ao pausar a campanha." };
    }
    await rpc(input.db, "eva_blast_reconcile_campaign", { p_campaign_id: campaign.id });
    return { kind: "ack" };
  };
}
