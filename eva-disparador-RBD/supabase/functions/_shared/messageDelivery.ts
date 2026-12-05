import type { SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import { ProviderError, sendMedia, sendText, type WhatsAppDevice } from "./whatsappProvider.ts";
import { logEvent } from "./request-security.ts";
import { failureReason, logFailure } from "./failure-log.ts";
import { hasCampaignReplyContext } from "./campaignReply.ts";
import { canonicalPhone } from "./phone.ts";
import {
  evaluateSalvyDeviceDispatchReadiness,
  type SalvyReadinessClient,
} from "./salvyDispatchReadiness.ts";

export type DeliverySource =
  | "agent"
  | "followup"
  | "appointment_reminder"
  | "transfer"
  | "clinic_activation"
  | "manual";

/**
 * Faixa "transacional 1:1" (Trem 47, F7): UMA mensagem a UM contato com vínculo com a
 * empresa, por um motivo da lista fechada. Só é consultada quando o guarda de sempre recusou
 * um envio SEM campanha; a decisão é do banco (public.eva_whatsapp_transactional_gate), atrás
 * da flag eva.whatsapp_transacional (desligada = recusa idêntica à de hoje).
 */
export type TransactionalReason =
  | "sistema"
  | "cobranca"
  | "lembrete_consulta"
  | "troca_numero"
  | "carrinho"
  | "pos_degustacao"
  | "aviso_pagamento"
  | "boas_vindas"
  | "pix_novo"
  | "flow_crm"
  | "aviso_vendedor"
  | "pedido_mobipedidos";
export type TransactionalOrigin = "flow" | "regua" | "sistema";
export type TransactionalDelivery = {
  reason: TransactionalReason;
  origin: TransactionalOrigin;
};

type DeliveryContext = {
  service: SupabaseClient;
  device: WhatsAppDevice & { id: string };
  conversationId?: string | null;
  agentId?: string | null;
  agentType?: string | null;
  replyScope?: "spontaneous" | "campaign" | null;
  incomingMessageId?: string | null;
  source: DeliverySource;
  idempotencyKey?: string | null;
  persistMessage?: boolean;
  auditContent?: string | null;
  /** Motivo e origem do envio transacional 1:1; sem isto a faixa nunca é usada. */
  transactional?: TransactionalDelivery | null;
};

export type DeliveryLane = "default" | "transactional";

type OutboxRecord = {
  id: string;
  conversation_id: string | null;
  device_id: string | null;
  source: DeliverySource;
  status: string;
  provider_message_id: string | null;
  content: string | null;
  media_url: string | null;
  media_type: string | null;
  existing: boolean;
};

export type ExternalEffect = "whatsapp" | "whatsapp_agent_reply" | "email" | "erp" | "salvy";
export type ExternalEffectMode = "disabled" | "allowlist" | "enabled";

export async function externalEffectMode(
  service: SupabaseClient,
  effect: ExternalEffect,
): Promise<ExternalEffectMode> {
  const { data, error } = await service.rpc("eva_external_effect_mode", {
    p_effect: effect,
  });
  if (error || !["disabled", "allowlist", "enabled"].includes(String(data))) {
    throw new ProviderError(503, "", "External effect guard is unavailable", {
      outcome: "rejected",
      category: "unavailable",
      code: "external_effect_guard_unavailable",
    });
  }
  return data as ExternalEffectMode;
}

export async function assertExternalEffectNotDisabled(
  service: SupabaseClient,
  effect: ExternalEffect,
): Promise<void> {
  if ((await externalEffectMode(service, effect)) !== "disabled") return;
  throw new ProviderError(423, "", "External effect is disabled", {
    outcome: "rejected",
    category: "unavailable",
    code: "external_effect_disabled",
  });
}

export async function externalEffectAllowed(
  service: SupabaseClient,
  effect: ExternalEffect,
  empresaId?: string | null,
): Promise<boolean> {
  const { data, error } = await service.rpc("eva_external_effect_allowed", {
    p_effect: effect,
    p_empresa_id: empresaId ?? null,
  });
  if (error) {
    throw new ProviderError(503, "", "External effect guard is unavailable", {
      outcome: "rejected",
      category: "unavailable",
      code: "external_effect_guard_unavailable",
    });
  }
  return data === true;
}

export async function assertExternalEffectAllowed(
  service: SupabaseClient,
  effect: ExternalEffect,
  empresaId?: string | null,
): Promise<void> {
  if (await externalEffectAllowed(service, effect, empresaId)) return;
  throw new ProviderError(423, "", "External effect is disabled", {
    outcome: "rejected",
    category: "unavailable",
    code: "external_effect_disabled",
  });
}

/** Resolves tenant ownership from the active device assignment, never caller input. */
export async function assertWhatsAppExternalEffectAllowed(
  service: SupabaseClient,
  deviceId: string,
  effect: "whatsapp" | "whatsapp_agent_reply" = "whatsapp",
  destination?: string | null,
  campaignId?: string | null,
  transactional?: TransactionalDelivery | null,
): Promise<DeliveryLane> {
  const { data: assignment, error } = await service
    .from("device_empresa_assignments")
    .select("empresa_id")
    .eq("device_id", deviceId)
    .is("released_at", null)
    .maybeSingle();
  if (error || !assignment?.empresa_id) {
    throw new ProviderError(423, "", "Device has no active tenant assignment", {
      outcome: "rejected",
      category: "unavailable",
      code: error ? "external_effect_assignment_unavailable" : "external_effect_assignment_missing",
    });
  }
  await assertExternalEffectAllowed(service, effect, assignment.empresa_id);
  if (effect === "whatsapp") {
    if (!destination) {
      throw new ProviderError(423, "", "WhatsApp destination is required", {
        outcome: "rejected",
        category: "unavailable",
        code: "whatsapp_destination_required",
      });
    }
    const { data: allowed, error: destinationError } = await service.rpc(
      "eva_whatsapp_destination_allowed",
      {
        p_empresa_id: assignment.empresa_id,
        p_campaign_id: campaignId ?? null,
        p_destination: destination,
      },
    );
    if (destinationError || allowed !== true) {
      // Faixa transacional 1:1: só sem campanha e só com motivo/origem. Flag desligada, erro
      // da RPC ou faixa ausente = a mesma recusa de sempre.
      let code = destinationError
        ? "whatsapp_destination_guard_unavailable"
        : "whatsapp_destination_not_allowed";
      if (!destinationError && !campaignId && transactional) {
        const decision = await transactionalGate(service, deviceId, destination, transactional);
        if (decision.allowed) return "transactional";
        if (decision.code && decision.code !== "transactional_disabled") {
          code = `whatsapp_transactional_${decision.code}`;
        }
      }
      throw new ProviderError(423, "", "WhatsApp destination is not allowed", {
        outcome: "rejected",
        category: "unavailable",
        code,
      });
    }
    // Regra do dono: mensagem transacional (Flow do CRM, régua, avisos) só para WhatsApp
    // validado, também quando o disparo global deixou passar pelo caminho de sempre.
    if (!campaignId && transactional) {
      const { data: validated, error: validatedError } = await service.rpc(
        "eva_whatsapp_destination_validated",
        { p_device_id: deviceId, p_destination: destination },
      );
      if (validatedError || validated !== true) {
        throw new ProviderError(423, "", "WhatsApp destination is not validated", {
          outcome: "rejected",
          category: "unavailable",
          code: "whatsapp_transactional_destination_whatsapp_not_validated",
        });
      }
      // Pela faixa de sempre o gate transacional não roda; o SAIR/descadastro do contato
      // precisa valer igual (lembrete, régua e proposta). Erro da RPC = recusa.
      const { data: blocked, error: blockedError } = await service.rpc(
        "eva_whatsapp_contact_blocked",
        { p_empresa_id: assignment.empresa_id, p_phone: destination },
      );
      if (blockedError || blocked !== false) {
        throw new ProviderError(423, "", "WhatsApp destination opted out", {
          outcome: "rejected",
          category: "unavailable",
          code: blockedError
            ? "whatsapp_transactional_suppression_unavailable"
            : "whatsapp_transactional_contact_blocked",
        });
      }
    }
  }
  return "default";
}

async function transactionalGate(
  service: SupabaseClient,
  deviceId: string,
  destination: string,
  transactional: TransactionalDelivery,
  outboxId: string | null = null,
): Promise<{ allowed: boolean; code: string | null }> {
  const { data, error } = await service.rpc("eva_whatsapp_transactional_gate", {
    p_device_id: deviceId,
    p_destination: destination,
    p_reason: transactional.reason,
    p_origin: transactional.origin,
    p_outbox_id: outboxId,
  });
  if (error || !data || typeof data !== "object") return { allowed: false, code: null };
  const decision = data as { allowed?: unknown; code?: unknown };
  return {
    allowed: decision.allowed === true,
    code: typeof decision.code === "string" ? decision.code : null,
  };
}

/**
 * Registra o envio da faixa transacional logo antes de sair (idempotente pelo outbox) e
 * reconfere todas as barreiras sob trava por contato e por chip. Recusa = não envia.
 */
async function reserveTransactionalDelivery(
  context: DeliveryContext,
  lane: DeliveryLane,
  destination: string,
  outboxId: string,
): Promise<void> {
  if (lane !== "transactional") return;
  if (!context.transactional) {
    throw new ProviderError(423, "", "Transactional context is missing", {
      outcome: "rejected",
      category: "unavailable",
      code: "whatsapp_transactional_context_missing",
    });
  }
  const decision = await transactionalGate(
    context.service,
    context.device.id,
    destination,
    context.transactional,
    outboxId,
  );
  if (decision.allowed) return;
  throw new ProviderError(423, "", "WhatsApp transactional delivery is not allowed", {
    outcome: "rejected",
    category: "unavailable",
    code: decision.code
      ? `whatsapp_transactional_${decision.code}`
      : "whatsapp_transactional_guard_unavailable",
  });
}

function resolveWhatsAppEffect(context: DeliveryContext): "whatsapp" | "whatsapp_agent_reply" {
  return context.source === "agent" &&
    (context.agentType === "receptive" || context.replyScope === "campaign")
    ? "whatsapp_agent_reply"
    : "whatsapp";
}

async function assertReactiveReplyDeliveryAllowed(
  context: DeliveryContext,
  destination: string,
): Promise<void> {
  if (resolveWhatsAppEffect(context) !== "whatsapp_agent_reply") return;
  if (!context.agentId || !context.conversationId) {
    throw new ProviderError(423, "", "Reactive reply context is incomplete", {
      outcome: "rejected",
      category: "unavailable",
      code: "reactive_reply_context_missing",
    });
  }

  const [{ data: agent, error: agentError }, { data: conversation, error: conversationError }] =
    await Promise.all([
      context.service
        .from("agents")
        .select("id, type, status")
        .eq("id", context.agentId)
        .maybeSingle(),
      context.service
        .from("conversations")
        .select("id, agent_id, device_id, contact_number, status, agent_paused")
        .eq("id", context.conversationId)
        .maybeSingle(),
    ]);

  if (
    agentError ||
    conversationError ||
    !agent ||
    !conversation ||
    agent.status !== "active" ||
    conversation.agent_id !== context.agentId ||
    conversation.device_id !== context.device.id ||
    conversation.agent_paused === true ||
    conversation.status !== "active"
  ) {
    throw new ProviderError(423, "", "Reactive reply is not eligible", {
      outcome: "rejected",
      category: "unavailable",
      code: "reactive_reply_not_eligible",
    });
  }

  if (canonicalPhone(destination) !== canonicalPhone(conversation.contact_number)) {
    throw new ProviderError(423, "", "Reactive reply destination is not eligible", {
      outcome: "rejected",
      category: "unavailable",
      code: "reactive_reply_destination_mismatch",
    });
  }

  const campaignReplyEligible =
    agent.type === "prospecting" &&
    context.replyScope === "campaign" &&
    (await hasCampaignReplyContext(context.service, {
      agentId: context.agentId,
      deviceId: context.device.id,
      conversationId: context.conversationId,
    }));

  if (agent.type !== "receptive" && !campaignReplyEligible) {
    throw new ProviderError(423, "", "Reactive reply is not eligible", {
      outcome: "rejected",
      category: "unavailable",
      code: "reactive_reply_not_eligible",
    });
  }
}

async function reserveReactiveReplyDeliveryScope(
  context: DeliveryContext,
  destination: string,
): Promise<void> {
  if (resolveWhatsAppEffect(context) !== "whatsapp_agent_reply") return;
  if (!context.agentId || !context.conversationId || !context.idempotencyKey) {
    throw new ProviderError(423, "", "Reactive reply idempotency is required", {
      outcome: "rejected",
      category: "unavailable",
      code: "reactive_reply_idempotency_missing",
    });
  }

  let { data: scopeReserved, error: scopeError } = await context.service.rpc(
    "eva_reserve_whatsapp_agent_reply_scope",
    {
      p_device_id: context.device.id,
      p_agent_id: context.agentId,
      p_conversation_id: context.conversationId,
      p_route_kind: context.replyScope === "campaign" ? "campaign_reply" : "spontaneous_inbound",
      p_idempotency_key: context.idempotencyKey,
      p_destination: destination,
      p_incoming_message_id: context.incomingMessageId ?? null,
    },
  );
  // The new RPC signature carries immutable inbound proof. During the ordered
  // Function-before-migration rollout only, fall back to the already-governed
  // six-argument signature when PostgREST has not discovered the new overload.
  // Once the migration is live, that legacy overload is deliberately closed.
  if (scopeError?.code === "PGRST202") {
    ({ data: scopeReserved, error: scopeError } = await context.service.rpc(
      "eva_reserve_whatsapp_agent_reply_scope",
      {
        p_device_id: context.device.id,
        p_agent_id: context.agentId,
        p_conversation_id: context.conversationId,
        p_route_kind: context.replyScope === "campaign" ? "campaign_reply" : "spontaneous_inbound",
        p_idempotency_key: context.idempotencyKey,
        p_destination: destination,
      },
    ));
  }
  if (scopeError || scopeReserved !== true) {
    throw new ProviderError(423, "", "Reactive reply scope is not allowed", {
      outcome: "rejected",
      category: "unavailable",
      code: scopeError ? "reactive_reply_scope_unavailable" : "reactive_reply_scope_denied",
    });
  }
}

function manualReplyDenied(code: string): ProviderError {
  return new ProviderError(423, "", "Manual reply is not eligible", {
    outcome: "rejected",
    category: "unavailable",
    code,
  });
}

async function destinationHash(destination: string): Promise<string> {
  const digest = await crypto.subtle.digest(
    "SHA-256",
    new TextEncoder().encode(canonicalPhone(destination)),
  );
  return Array.from(new Uint8Array(digest), (byte) => byte.toString(16).padStart(2, "0")).join("");
}

/**
 * A seller answering in the Eva inbox replies to someone who wrote to this
 * chip; it is not outreach, so the campaign destination allowlist does not
 * apply (it requires a campaign and always refused these sends). The reply is
 * allowed only inside the device's tenant, with the WhatsApp effect allowed
 * for it, on a paused conversation of this device and contact that has an
 * inbound message from this device, and never to a suppressed destination.
 */
async function assertManualReplyDeliveryAllowed(
  context: DeliveryContext,
  destination: string,
): Promise<void> {
  if (!context.conversationId) throw manualReplyDenied("manual_reply_conversation_missing");
  const { data: assignment, error: assignmentError } = await context.service
    .from("device_empresa_assignments")
    .select("empresa_id, product_key")
    .eq("device_id", context.device.id)
    .is("released_at", null)
    .maybeSingle();
  if (assignmentError || !assignment?.empresa_id) {
    throw new ProviderError(423, "", "Device has no active tenant assignment", {
      outcome: "rejected",
      category: "unavailable",
      code: assignmentError
        ? "external_effect_assignment_unavailable"
        : "external_effect_assignment_missing",
    });
  }
  await assertExternalEffectAllowed(context.service, "whatsapp", assignment.empresa_id);

  const { data: conversation, error: conversationError } = await context.service
    .from("conversations")
    .select("id, empresa_id, device_id, contact_number, agent_paused, archived_at")
    .eq("id", context.conversationId)
    .maybeSingle();
  if (conversationError) throw manualReplyDenied("manual_reply_guard_unavailable");
  if (
    !conversation ||
    conversation.empresa_id !== assignment.empresa_id ||
    conversation.device_id !== context.device.id ||
    conversation.agent_paused !== true ||
    conversation.archived_at
  ) {
    throw manualReplyDenied("manual_reply_not_eligible");
  }
  const canonicalDestination = canonicalPhone(destination);
  if (
    !canonicalDestination ||
    canonicalDestination !== canonicalPhone(conversation.contact_number)
  ) {
    throw manualReplyDenied("manual_reply_destination_mismatch");
  }

  // SAIR vale por produto (decisão do dono, 29/10): a supressão de outro produto não barra a
  // resposta neste chip; a sem produto (antiga ou de todos) barra sempre. Chip sem produto:
  // qualquer supressão barra.
  const product = String((assignment as { product_key?: string | null }).product_key ?? "").trim();
  let suppressionQuery = context.service
    .from("crm_contact_suppressions")
    .select("id")
    .eq("empresa_id", assignment.empresa_id)
    .eq("active", true)
    .in("channel", ["all", "whatsapp"])
    .eq("destination_hash", await destinationHash(canonicalDestination));
  if (/^[A-Za-z0-9_]{2,40}$/.test(product)) {
    suppressionQuery = suppressionQuery.or(`product_key.is.null,product_key.ilike.${product}`);
  }
  const [{ data: inbound, error: inboundError }, { data: suppressed, error: suppressionError }] =
    await Promise.all([
      context.service
        .from("messages")
        .select("id")
        .eq("conversation_id", conversation.id)
        .eq("role", "user")
        .eq("source_device_id", context.device.id)
        .limit(1),
      suppressionQuery.limit(1),
    ]);
  if (inboundError || suppressionError) throw manualReplyDenied("manual_reply_guard_unavailable");
  if ((suppressed ?? []).length > 0) throw manualReplyDenied("manual_reply_destination_suppressed");
  if ((inbound ?? []).length === 0) throw manualReplyDenied("manual_reply_without_inbound");
}

export async function assertWhatsAppDeliveryAllowed(
  context: DeliveryContext,
  destination: string,
): Promise<DeliveryLane> {
  let lane: DeliveryLane = "default";
  if (context.source === "manual") {
    await assertManualReplyDeliveryAllowed(context, destination);
  } else {
    lane = await assertWhatsAppExternalEffectAllowed(
      context.service,
      context.device.id,
      resolveWhatsAppEffect(context),
      destination,
      null,
      context.transactional ?? null,
    );
  }
  await assertReactiveReplyDeliveryAllowed(context, destination);
  await assertSalvyDeliveryReady(context.service, context.device.id);
  return lane;
}

/** A Salvy-backed device sends only after its WhatsApp activation was confirmed. */
async function assertSalvyDeliveryReady(service: SupabaseClient, deviceId: string): Promise<void> {
  const readiness = await evaluateSalvyDeviceDispatchReadiness(
    service as unknown as SalvyReadinessClient,
    deviceId,
  );
  if (readiness.ready) return;
  throw new ProviderError(423, "", "Salvy-backed device is not dispatch-ready", {
    outcome: "rejected",
    category: "unavailable",
    code: readiness.code,
  });
}

async function findOutboxByKey(
  context: DeliveryContext,
): Promise<Omit<OutboxRecord, "existing"> | null> {
  if (!context.idempotencyKey) return null;
  const { data, error } = await context.service
    .from("message_delivery_outbox")
    .select(
      "id, conversation_id, device_id, source, status, provider_message_id, content, media_url, media_type",
    )
    .eq("idempotency_key", context.idempotencyKey)
    .maybeSingle();
  if (error) throw error;
  return data ?? null;
}

async function createOutbox(
  context: DeliveryContext,
  payload: { content?: string | null; mediaUrl?: string | null; mediaType?: string | null },
): Promise<OutboxRecord> {
  const existing = await findOutboxByKey(context);
  if (existing) return { ...existing, existing: true };

  const { data, error } = await context.service
    .from("message_delivery_outbox")
    .insert({
      conversation_id: context.conversationId ?? null,
      agent_id: context.agentId ?? null,
      device_id: context.device.id,
      source: context.source,
      idempotency_key: context.idempotencyKey ?? null,
      content: context.auditContent ?? payload.content ?? null,
      media_url: payload.mediaUrl ?? null,
      media_type: payload.mediaType ?? null,
      status: "pending",
    })
    .select(
      "id, conversation_id, device_id, source, status, provider_message_id, content, media_url, media_type",
    )
    .single();
  if (error?.code === "23505" && context.idempotencyKey) {
    const raced = await findOutboxByKey(context);
    if (raced) return { ...raced, existing: true };
  }
  if (error || !data?.id) throw error ?? new Error("Failed to create delivery outbox entry");
  return { ...data, existing: false };
}

function resolveExistingDelivery(record: OutboxRecord) {
  if (!record.existing || record.status === "pending") return null;
  if (["accepted", "delivered", "read"].includes(record.status)) {
    return {
      ok: true,
      outcome: "confirmed" as const,
      messageId: record.provider_message_id,
      raw: { idempotent: true },
    };
  }
  const uncertain = record.status === "sending" || record.status === "delivery_unknown";
  throw new ProviderError(uncertain ? 503 : 409, "", "Delivery already has a terminal state", {
    outcome: uncertain ? "unknown" : "rejected",
    category: uncertain ? "unavailable" : "unknown",
    code: uncertain ? "idempotent_delivery_uncertain" : "idempotent_delivery_closed",
  });
}

function assertExistingOutboxMatches(
  context: DeliveryContext,
  record: OutboxRecord,
  payload: { content?: string | null; mediaUrl?: string | null; mediaType?: string | null },
) {
  if (
    record.conversation_id !== (context.conversationId ?? null) ||
    record.device_id !== context.device.id ||
    record.source !== context.source ||
    record.content !== (context.auditContent ?? payload.content ?? null) ||
    record.media_url !== (payload.mediaUrl ?? null) ||
    record.media_type !== (payload.mediaType ?? null)
  ) {
    throw new ProviderError(409, "", "Idempotency key payload mismatch", {
      outcome: "rejected",
      category: "validation",
      code: "idempotency_key_payload_mismatch",
    });
  }
}

async function resolveLostAttempt(
  context: DeliveryContext,
  payload: { content?: string | null; mediaUrl?: string | null; mediaType?: string | null },
) {
  const raced = await findOutboxByKey(context);
  if (!raced) throw new Error("Delivery outbox claim was lost.");
  const existing = { ...raced, existing: true };
  assertExistingOutboxMatches(context, existing, payload);
  const result = resolveExistingDelivery(existing);
  if (!result) {
    throw new ProviderError(503, "", "Delivery claim is unresolved", {
      outcome: "unknown",
      category: "unavailable",
      code: "idempotent_delivery_claim_unresolved",
    });
  }
  await persistConfirmedMessage(context, existing.id, {
    content: existing.content,
    mediaUrl: existing.media_url,
    mediaType: existing.media_type,
  });
  return result;
}

async function markAttempt(service: SupabaseClient, outboxId: string): Promise<boolean> {
  const { data: current } = await service
    .from("message_delivery_outbox")
    .select("attempt_count")
    .eq("id", outboxId)
    .single();
  const { data, error } = await service
    .from("message_delivery_outbox")
    .update({
      status: "sending",
      attempt_count: Number(current?.attempt_count ?? 0) + 1,
      last_attempt_at: new Date().toISOString(),
      updated_at: new Date().toISOString(),
    })
    .eq("id", outboxId)
    .eq("status", "pending")
    .select("id")
    .maybeSingle();
  if (error) throw error;
  return Boolean(data?.id);
}

/**
 * One line per WhatsApp send that did not go out (guard refusal, provider
 * rejection, unknown outcome or lost receipt). Never the number or the text:
 * only source, device, provider classification and HTTP status.
 */
function logDeliveryFailure(
  context: DeliveryContext,
  error: unknown,
  stage: "guard" | "send" | "receipt",
  fallback = "delivery_failed",
): void {
  const providerError = error instanceof ProviderError ? error : null;
  logFailure({
    fn: "whatsapp-delivery",
    event:
      stage === "guard"
        ? "whatsapp_delivery_refused"
        : providerError?.outcome === "unknown" || stage === "receipt"
          ? "whatsapp_delivery_unknown"
          : "whatsapp_delivery_failed",
    reason: providerError?.code || failureReason(error, fallback),
    status: providerError?.status ?? null,
    context: {
      stage,
      source: context.source,
      device_id: context.device.id,
      provider: context.device.provider ?? null,
      category: providerError?.category ?? null,
      operation: providerError?.operation ?? null,
      reply_scope: context.replyScope ?? null,
      transactional_reason: context.transactional?.reason ?? null,
      transactional_origin: context.transactional?.origin ?? null,
    },
  });
}

async function assertDeliveryAllowedLogged(
  context: DeliveryContext,
  number: string,
): Promise<void> {
  try {
    await assertWhatsAppDeliveryAllowed(context, number);
  } catch (error) {
    logDeliveryFailure(context, error, "guard", "delivery_guard_failed");
    throw error;
  }
}

async function markFailure(
  service: SupabaseClient,
  outboxId: string,
  error: unknown,
): Promise<void> {
  const providerError = error instanceof ProviderError ? error : null;
  const status = providerError?.outcome === "unknown" ? "delivery_unknown" : "failed";
  await service
    .from("message_delivery_outbox")
    .update({
      status,
      provider_category: providerError?.category ?? "unknown",
      provider_code: providerError?.code ?? "delivery_failed",
      last_error:
        status === "delivery_unknown"
          ? "O provedor não confirmou se a mensagem foi entregue."
          : "O provedor rejeitou a mensagem.",
      updated_at: new Date().toISOString(),
    })
    .eq("id", outboxId);
}

async function markAccepted(
  service: SupabaseClient,
  outboxId: string,
  providerMessageId: string | null,
): Promise<void> {
  const now = new Date().toISOString();
  const { error } = await service
    .from("message_delivery_outbox")
    .update({
      status: "accepted",
      provider_message_id: providerMessageId,
      provider_category: "ok",
      provider_code: null,
      last_error: null,
      sent_at: now,
      accepted_at: now,
      updated_at: now,
    })
    .eq("id", outboxId);
  if (error) throw error;
}

async function markPostSendUnknown(service: SupabaseClient, outboxId: string): Promise<void> {
  await service
    .from("message_delivery_outbox")
    .update({
      status: "delivery_unknown",
      provider_category: "unknown",
      provider_code: "delivery_confirmation_persistence_failed",
      last_error: "A confirmação do provedor não pôde ser persistida.",
      updated_at: new Date().toISOString(),
    })
    .eq("id", outboxId);
}

async function persistConfirmedMessage(
  context: DeliveryContext,
  outboxId: string,
  values: { content?: string | null; mediaUrl?: string | null; mediaType?: string | null },
): Promise<void> {
  if (context.persistMessage === false || !context.conversationId) return;
  const { error } = await context.service.from("messages").insert({
    conversation_id: context.conversationId,
    role: "assistant",
    content: context.auditContent ?? values.content ?? null,
    media_url: values.mediaUrl ?? null,
    media_type: values.mediaType ?? null,
    delivery_outbox_id: outboxId,
  });
  if (error?.code === "23505") return;
  if (error) {
    logEvent("confirmed_delivery_message_persistence_failed", {
      conversation_id: context.conversationId,
      error_type: "database_error",
    });
    throw error;
  }
}

// A provider rate limit (429) rejects the send before anything leaves, so the
// job retries and must answer with fresh delivery keys. Any other non-pending
// row (accepted, sending, unknown, or another rejection) closes the job.
const isRetryableRejection = (row: { status: string; provider_category?: string | null }) =>
  row.status === "failed" && row.provider_category === "rate_limit";

export async function recoverAgentJobDeliveries(
  service: SupabaseClient,
  jobId: string,
): Promise<{ terminal: boolean; recovered: number; retryGeneration: number }> {
  const { data: rows, error } = await service
    .from("message_delivery_outbox")
    .select(
      "id, conversation_id, content, media_url, media_type, status, provider_category, idempotency_key",
    )
    .like("idempotency_key", `agent:${jobId}:%`);
  if (error) throw error;

  let recovered = 0;
  for (const row of rows ?? []) {
    if (!["accepted", "delivered", "read"].includes(row.status) || !row.conversation_id) continue;
    const { error: insertError } = await service.from("messages").insert({
      conversation_id: row.conversation_id,
      role: "assistant",
      content: row.content,
      media_url: row.media_url,
      media_type: row.media_type,
      delivery_outbox_id: row.id,
    });
    if (!insertError || insertError.code === "23505") recovered += 1;
    else throw insertError;
  }

  return {
    terminal: (rows ?? []).some((row) => row.status !== "pending" && !isRetryableRejection(row)),
    recovered,
    retryGeneration: (rows ?? []).filter(isRetryableRejection).length,
  };
}

/** Delivery key of an agent job attempt; each retry after a 429 gets new keys. */
export function agentJobDeliveryKey(jobId: string, retryGeneration: number, sequence: number) {
  return retryGeneration > 0
    ? `agent:${jobId}:r${retryGeneration}:${sequence}`
    : `agent:${jobId}:${sequence}`;
}

export async function deliverTextMessage(
  context: DeliveryContext,
  number: string,
  content: string,
) {
  await assertDeliveryAllowedLogged(context, number);
  const payload = { content };
  const outbox = await createOutbox(context, payload);
  if (outbox.existing) assertExistingOutboxMatches(context, outbox, payload);
  const existingResult = resolveExistingDelivery(outbox);
  if (existingResult) {
    await persistConfirmedMessage(context, outbox.id, {
      content: outbox.content,
      mediaUrl: outbox.media_url,
      mediaType: outbox.media_type,
    });
    return existingResult;
  }
  if (!(await markAttempt(context.service, outbox.id))) {
    return await resolveLostAttempt(context, payload);
  }
  let result;
  try {
    const lane = await assertWhatsAppDeliveryAllowed(context, number);
    await reserveReactiveReplyDeliveryScope(context, number);
    await reserveTransactionalDelivery(context, lane, number, outbox.id);
    result = await sendText(context.device, number, content);
  } catch (error) {
    logDeliveryFailure(context, error, "send");
    await markFailure(context.service, outbox.id, error);
    throw error;
  }
  try {
    await markAccepted(context.service, outbox.id, result.messageId ?? null);
  } catch (receiptError) {
    logDeliveryFailure(
      context,
      receiptError,
      "receipt",
      "delivery_confirmation_persistence_failed",
    );
    await markPostSendUnknown(context.service, outbox.id);
    throw new ProviderError(503, "", "Delivery confirmation persistence failed", {
      outcome: "unknown",
      category: "unknown",
      code: "delivery_confirmation_persistence_failed",
    });
  }
  await persistConfirmedMessage(context, outbox.id, { content });
  return result;
}

export async function deliverMediaMessage(
  context: DeliveryContext,
  number: string,
  mediaUrl: string,
  mediaType: string,
  caption = "",
) {
  await assertDeliveryAllowedLogged(context, number);
  const payload = {
    content: caption || null,
    mediaUrl,
    mediaType,
  };
  const outbox = await createOutbox(context, payload);
  if (outbox.existing) assertExistingOutboxMatches(context, outbox, payload);
  const existingResult = resolveExistingDelivery(outbox);
  if (existingResult) {
    await persistConfirmedMessage(context, outbox.id, {
      content: outbox.content,
      mediaUrl: outbox.media_url,
      mediaType: outbox.media_type,
    });
    return existingResult;
  }
  if (!(await markAttempt(context.service, outbox.id))) {
    return await resolveLostAttempt(context, payload);
  }
  let result;
  try {
    const lane = await assertWhatsAppDeliveryAllowed(context, number);
    await reserveReactiveReplyDeliveryScope(context, number);
    await reserveTransactionalDelivery(context, lane, number, outbox.id);
    result = await sendMedia(context.device, number, mediaUrl, mediaType, caption);
  } catch (error) {
    logDeliveryFailure(context, error, "send");
    await markFailure(context.service, outbox.id, error);
    throw error;
  }
  try {
    await markAccepted(context.service, outbox.id, result.messageId ?? null);
  } catch (receiptError) {
    logDeliveryFailure(
      context,
      receiptError,
      "receipt",
      "delivery_confirmation_persistence_failed",
    );
    await markPostSendUnknown(context.service, outbox.id);
    throw new ProviderError(503, "", "Delivery confirmation persistence failed", {
      outcome: "unknown",
      category: "unknown",
      code: "delivery_confirmation_persistence_failed",
    });
  }
  await persistConfirmedMessage(context, outbox.id, {
    content: caption || null,
    mediaUrl,
    mediaType,
  });
  return result;
}

/**
 * Sends one generated voice note without persisting its transient base64/data
 * URL. The existing outbox, reactive-reply scope, idempotency and provider
 * receipt remain the only dispatch authority; database records retain only the
 * approved EVA text and `media_type=audio`.
 */
export async function deliverEphemeralAudioMessage(
  context: DeliveryContext,
  number: string,
  audioDataUrl: string,
  approvedText: string,
) {
  if (!audioDataUrl.startsWith("data:audio/")) {
    throw new ProviderError(422, "", "Generated audio payload is invalid", {
      outcome: "rejected",
      category: "validation",
      code: "generated_audio_invalid",
    });
  }
  await assertDeliveryAllowedLogged(context, number);
  const payload = {
    content: approvedText,
    mediaUrl: null,
    mediaType: "audio",
  };
  const outbox = await createOutbox(context, payload);
  if (outbox.existing) assertExistingOutboxMatches(context, outbox, payload);
  const existingResult = resolveExistingDelivery(outbox);
  if (existingResult) {
    await persistConfirmedMessage(context, outbox.id, {
      content: outbox.content,
      mediaUrl: null,
      mediaType: "audio",
    });
    return existingResult;
  }
  if (!(await markAttempt(context.service, outbox.id))) {
    return await resolveLostAttempt(context, payload);
  }
  let result;
  try {
    const lane = await assertWhatsAppDeliveryAllowed(context, number);
    await reserveReactiveReplyDeliveryScope(context, number);
    await reserveTransactionalDelivery(context, lane, number, outbox.id);
    result = await sendMedia(context.device, number, audioDataUrl, "ptt", "");
  } catch (error) {
    logDeliveryFailure(context, error, "send");
    await markFailure(context.service, outbox.id, error);
    throw error;
  }
  try {
    await markAccepted(context.service, outbox.id, result.messageId ?? null);
  } catch (receiptError) {
    logDeliveryFailure(
      context,
      receiptError,
      "receipt",
      "delivery_confirmation_persistence_failed",
    );
    await markPostSendUnknown(context.service, outbox.id);
    throw new ProviderError(503, "", "Delivery confirmation persistence failed", {
      outcome: "unknown",
      category: "unknown",
      code: "delivery_confirmation_persistence_failed",
    });
  }
  await persistConfirmedMessage(context, outbox.id, {
    content: approvedText,
    mediaUrl: null,
    mediaType: "audio",
  });
  return result;
}
