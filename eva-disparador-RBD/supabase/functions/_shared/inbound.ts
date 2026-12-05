import { canonicalPhone } from "./phone.ts";
import { decideWarmupInbound, holdWarmupReview } from "./warmupInbound.ts";
import { blacklistPhoneMatches, readBlacklistRows } from "./blacklist.ts";
import { logEvent } from "./request-security.ts";
import { resolveCampaignReplyLink, type CampaignReplyLink } from "./campaignReply.ts";
import {
  hasScheduledAppointment,
  isBareCancelRequest,
  isInboundOptoutRequest,
  persistInboundOptout,
  persistUnroutedInboundOptout,
} from "./optout.ts";
import { interceptSensitiveInbound, type InboundInterception } from "./whatsapp-chat-intercept.ts";

const AGENT_COLS = "id, user_id, status, type, prompt_compiled, llm_provider, llm_model";
const STOPPED_CONVERSATION_STATUSES = new Set(["transferred", "closed", "paused"]);

type SupabaseLike = any;

type RouteResolution = {
  conversation_id: string | null;
  agent_id: string | null;
  route_reason: string | null;
  routing_conflict: boolean | null;
};

type ConversationRow = {
  id: string;
  empresa_id: string | null;
  agent_id: string;
  device_id: string | null;
  instance_name: string | null;
  contact_number: string;
  contact_name: string | null;
  status: string;
  agent_paused: boolean;
  is_waiting_reply: boolean;
  campaign_id: string | null;
  blast_contact_id: string | null;
  archived_at?: string | null;
};

type AgentRow = {
  id: string;
  user_id: string;
  status: string;
  type: string | null;
  prompt_compiled: string | null;
  llm_provider: string | null;
  llm_model: string | null;
};

type InboundMessageRow = {
  id: string;
  conversation_id: string;
};

export type DispatchInboundMessageInput = {
  supabase: SupabaseLike;
  device: { id: string; instance_name?: string | null };
  instanceName: string;
  contactNumber: string;
  contactName: string;
  content: string;
  externalMessageId?: string | null;
  /** Item de "revisar" do aquecimento observado: segue o funil, só a resposta da IA fica segurada. */
  warmupReviewId?: string | null;
  mediaUrl?: string | null;
  mediaType?: string | null;
  /**
   * Store and route the inbound message, but leave its agent hand-off to a
   * separate governed pre-processor.  This is used for audio while the
   * private transcription worker owns the only transition into the existing
   * agent_message_jobs queue.
   */
  deferAgentMessageEnqueue?: boolean;
  /** Technical shadow telemetry context. It never changes routing or delivery. */
  traceId?: string | null;
  logSource: string;
};

export type DispatchInboundMessageResult = {
  body: Record<string, unknown>;
  status?: number;
};

/**
 * Restores the normal durable hand-off for an inbound message that was first
 * held by an optional pre-processor.  The queue RPC is the same idempotent
 * canonical path used by ordinary inbound text; it is intentionally not a
 * second audio queue.
 */
export async function enqueueDeferredInboundMessage(
  supabase: SupabaseLike,
  deferred: Record<string, unknown>,
): Promise<string | null> {
  if (deferred.deferred !== true) return null;

  const incomingMessageId = deferred.incoming_message_id;
  const conversationId = deferred.conversation_id;
  const agentId = deferred.agent_id;
  const deviceId = deferred.device_id;
  if (
    typeof incomingMessageId !== "string" ||
    typeof conversationId !== "string" ||
    typeof agentId !== "string" ||
    (typeof deviceId !== "string" && deviceId !== null)
  ) {
    throw new Error("Deferred inbound message is missing canonical routing references.");
  }

  return await enqueueInboundMessageJob(supabase, {
    incomingMessageId,
    conversationId,
    agentId,
    deviceId,
    traceId: typeof deferred.trace_id === "string" ? deferred.trace_id : null,
  });
}

async function resolveInboundRoute(
  supabase: SupabaseLike,
  deviceId: string,
  contactNumber: string,
): Promise<RouteResolution | null> {
  const { data, error } = await supabase.rpc("resolve_inbound_route", {
    p_device_id: deviceId,
    p_phone: contactNumber,
  });
  if (error) throw error;
  if (Array.isArray(data)) return (data[0] ?? null) as RouteResolution | null;
  return (data ?? null) as RouteResolution | null;
}

async function loadAgentById(supabase: SupabaseLike, agentId: string): Promise<AgentRow | null> {
  const { data, error } = await supabase
    .from("agents")
    .select(AGENT_COLS)
    .eq("id", agentId)
    .maybeSingle();
  if (error) throw error;
  return (data as AgentRow | null) ?? null;
}

async function loadConversationById(
  supabase: SupabaseLike,
  conversationId: string,
): Promise<ConversationRow | null> {
  const { data, error } = await supabase
    .from("conversations")
    .select(
      "id, empresa_id, agent_id, device_id, instance_name, contact_number, contact_name, status, agent_paused, is_waiting_reply, campaign_id, blast_contact_id, archived_at",
    )
    .eq("id", conversationId)
    .maybeSingle();
  if (error) throw error;
  return (data as ConversationRow | null) ?? null;
}

async function loadExistingInboundMessage(
  supabase: SupabaseLike,
  externalMessageId: string | null | undefined,
  deviceId: string,
): Promise<InboundMessageRow | null> {
  if (!externalMessageId) return null;
  const { data, error } = await supabase
    .from("messages")
    .select("id, conversation_id")
    .eq("source_device_id", deviceId)
    .eq("role", "user")
    .eq("evolution_message_id", externalMessageId)
    .maybeSingle();
  if (error) throw error;
  return (data as InboundMessageRow | null) ?? null;
}

function conversationMatchesInboundScope(
  conversation: ConversationRow,
  input: Pick<DispatchInboundMessageInput, "device" | "contactNumber">,
): boolean {
  return (
    conversation.device_id === input.device.id &&
    canonicalPhone(conversation.contact_number) === canonicalPhone(input.contactNumber)
  );
}

async function upsertConversation(
  supabase: SupabaseLike,
  params: {
    agentId: string;
    deviceId: string;
    instanceName: string;
    contactNumber: string;
    contactName: string;
    campaignLink?: CampaignReplyLink | null;
  },
): Promise<ConversationRow | null> {
  const { data: inserted, error: insertError } = await supabase
    .from("conversations")
    .insert({
      agent_id: params.agentId,
      device_id: params.deviceId,
      instance_name: params.instanceName,
      contact_number: params.contactNumber,
      contact_name: params.contactName,
      status: "active",
      campaign_id: params.campaignLink?.campaignId ?? null,
      blast_contact_id: params.campaignLink?.blastContactId ?? null,
    })
    .select(
      "id, empresa_id, agent_id, device_id, instance_name, contact_number, contact_name, status, agent_paused, is_waiting_reply, campaign_id, blast_contact_id",
    )
    .maybeSingle();
  if (!insertError && inserted) return inserted as ConversationRow;
  if (insertError?.code !== "23505") throw insertError;

  const { data: fetched, error: fetchError } = await supabase
    .from("conversations")
    .select(
      "id, empresa_id, agent_id, device_id, instance_name, contact_number, contact_name, status, agent_paused, is_waiting_reply",
    )
    .eq("agent_id", params.agentId)
    .eq("device_id", params.deviceId)
    .eq("contact_number", params.contactNumber)
    .is("archived_at", null)
    .order("created_at", { ascending: false })
    .limit(1)
    .maybeSingle();
  if (fetchError) throw fetchError;
  if (fetched?.status === "closed") {
    const { data: reopened, error: reopenError } = await supabase
      .from("conversations")
      .update({
        status: "active",
        agent_paused: false,
        is_waiting_reply: false,
        last_message_at: new Date().toISOString(),
      })
      .eq("id", fetched.id)
      .is("archived_at", null)
      .select(
        "id, empresa_id, agent_id, device_id, instance_name, contact_number, contact_name, status, agent_paused, is_waiting_reply, campaign_id, blast_contact_id",
      )
      .maybeSingle();
    if (reopenError) throw reopenError;
    return (reopened as ConversationRow | null) ?? null;
  }
  return (fetched as ConversationRow | null) ?? null;
}

async function updateConversationContactName(
  supabase: SupabaseLike,
  conversationId: string,
  contactName: string,
): Promise<void> {
  const { error } = await supabase
    .from("conversations")
    .update({ contact_name: contactName })
    .eq("id", conversationId);
  if (error) throw error;
}

async function touchConversation(supabase: SupabaseLike, conversationId: string): Promise<void> {
  const { error } = await supabase
    .from("conversations")
    .update({ last_message_at: new Date().toISOString() })
    .eq("id", conversationId);
  if (error) throw error;
}

async function clearWaitingReply(supabase: SupabaseLike, conversationId: string): Promise<void> {
  const { error } = await supabase
    .from("conversations")
    .update({ is_waiting_reply: false })
    .eq("id", conversationId);
  if (error) throw error;
}

async function closeBlacklistedConversations(
  supabase: SupabaseLike,
  params: {
    agentId: string;
    deviceId: string;
    contactNumber: string;
  },
): Promise<void> {
  const { error } = await supabase
    .from("conversations")
    .update({ status: "closed", agent_paused: true, paused_by: "ai", is_waiting_reply: false })
    .eq("agent_id", params.agentId)
    .eq("device_id", params.deviceId)
    .eq("contact_number", params.contactNumber)
    .in("status", ["active", "paused"]);
  if (error) throw error;
}

async function insertOrReuseInboundMessage(
  supabase: SupabaseLike,
  params: {
    conversationId: string;
    content: string;
    externalMessageId?: string | null;
    deviceId: string;
    contactNumber: string;
    mediaUrl?: string | null;
    mediaType?: string | null;
  },
): Promise<{ duplicate: boolean; messageId: string; conversationId: string }> {
  const insertPayload = {
    conversation_id: params.conversationId,
    role: "user",
    content: params.content,
    evolution_message_id: params.externalMessageId ?? undefined,
    media_url: params.mediaUrl ?? null,
    media_type: params.mediaType ?? null,
  };

  const { data, error } = await supabase
    .from("messages")
    .insert(insertPayload)
    .select("id, conversation_id")
    .maybeSingle();

  if (!error && data) {
    return {
      duplicate: false,
      messageId: data.id,
      conversationId: data.conversation_id,
    };
  }

  if (error?.code === "23505" && params.externalMessageId) {
    const existing = await loadExistingInboundMessage(
      supabase,
      params.externalMessageId,
      params.deviceId,
    );
    if (existing) {
      const existingConversation = await loadConversationById(supabase, existing.conversation_id);
      if (
        !existingConversation ||
        !conversationMatchesInboundScope(existingConversation, {
          device: { id: params.deviceId },
          contactNumber: params.contactNumber,
        })
      ) {
        throw new Error("Inbound duplicate does not match the current device and contact.");
      }
      return {
        duplicate: true,
        messageId: existing.id,
        conversationId: existing.conversation_id,
      };
    }
  }

  throw error ?? new Error("Failed to persist inbound message.");
}

async function enqueueInboundMessageJob(
  supabase: SupabaseLike,
  params: {
    incomingMessageId: string;
    conversationId: string;
    agentId: string;
    deviceId: string | null;
    traceId?: string | null;
  },
): Promise<string> {
  const { data, error } = await supabase.rpc("enqueue_agent_message_job", {
    p_incoming_message_id: params.incomingMessageId,
    p_conversation_id: params.conversationId,
    p_agent_id: params.agentId,
    p_device_id: params.deviceId,
  });
  if (error) throw error;
  if (!data) throw new Error("enqueue_agent_message_job returned no job id.");
  // The existing canonical queue remains the authority. Trace attachment is
  // best-effort metadata only, so an unmigrated or unavailable telemetry
  // surface cannot interrupt inbound processing.
  if (params.traceId) {
    try {
      await supabase
        .from("agent_message_jobs")
        .update({ trace_id: params.traceId })
        .eq("id", data as string);
    } catch (_) {
      // fail-open by design
    }
  }
  return data as string;
}

async function materializeCrmLeadForNewInboundMessage(
  supabase: SupabaseLike,
  messageId: string,
  input: Pick<DispatchInboundMessageInput, "logSource">,
): Promise<void> {
  const { data, error } = await supabase.rpc("eva_crm_materialize_lead_for_new_message", {
    p_message_id: messageId,
  });

  if (error) {
    // CRM materialization is an internal projection. It must never replay or
    // block the durable inbound message path, and it never invokes a provider.
    logEvent(`${input.logSource}_crm_lead_materialization_failed`, {
      error_code: error.code ?? "unknown",
    });
    return;
  }

  logEvent(`${input.logSource}_crm_lead_materialized`, {
    outcome: data ? "materialized" : "not_eligible",
  });
}

async function registerMessageVariationReply(
  supabase: SupabaseLike,
  messageId: string,
  input: Pick<DispatchInboundMessageInput, "logSource">,
): Promise<void> {
  try {
    const { error } = await supabase.rpc("eva_mv_registrar_resposta", {
      p_message_id: messageId,
    });
    if (!error) return;
    // Attribution is a best-effort projection. The durable inbound message and
    // the existing CRM materialization must continue even before this optional
    // feature's migration has reached every environment.
    logEvent(`${input.logSource}_message_variation_reply_failed`, {
      error_code: error.code ?? "unknown",
    });
  } catch (_) {
    logEvent(`${input.logSource}_message_variation_reply_failed`, {
      error_code: "unknown",
    });
  }
}

async function isInboundReplyQueueAllowed(
  supabase: SupabaseLike,
  empresaId: string | null,
): Promise<boolean> {
  if (!empresaId) return false;
  const { data, error } = await supabase.rpc("eva_inbound_reply_queue_allowed", {
    p_empresa_id: empresaId,
  });
  if (error) {
    // The inbound message and its CRM projection are already durable.  Never
    // turn an unavailable control plane into an accidental automated reply.
    logEvent("inbound_reply_queue_control_unavailable", { error_code: error.code ?? "unknown" });
    return false;
  }
  return data === true || data === "true";
}

async function enqueueRoutingConflict(
  supabase: SupabaseLike,
  input: DispatchInboundMessageInput,
): Promise<string> {
  if (!input.externalMessageId)
    throw new Error("Inbound message id is required for routing conflict");
  const { data, error } = await supabase.rpc("enqueue_inbound_routing_conflict", {
    p_device_id: input.device.id,
    p_external_message_id: input.externalMessageId,
    p_instance_name: input.instanceName,
    p_contact_number: input.contactNumber,
    p_contact_name: input.contactName || null,
    p_content: input.content || null,
    p_media_url: input.mediaUrl ?? null,
    p_media_type: input.mediaType ?? null,
  });
  if (error) throw error;
  if (!data) throw new Error("enqueue_inbound_routing_conflict returned no id");
  return data as string;
}

export type UnroutedInboundReason = "no_route_agent" | "missing_agent" | "inactive_agent";

/**
 * A message nobody can answer (no agent for it) goes to the "Sem atendente" queue
 * of the Inbox instead of disappearing. Never throws: before this queue the
 * message was dropped, so a failure here only logs and keeps that old outcome.
 */
async function recordUnroutedInbound(
  input: DispatchInboundMessageInput,
  reason: UnroutedInboundReason,
): Promise<string | null> {
  await recordUnroutedInboundOptout(input);
  if (!input.externalMessageId) {
    logEvent(`${input.logSource}_unrouted_without_message_id`, { device_id: input.device.id });
    return null;
  }
  const { data, error } = await input.supabase.rpc("eva_inbound_unrouted_record", {
    p_device_id: input.device.id,
    p_external_message_id: input.externalMessageId,
    p_instance_name: input.instanceName,
    p_contact_number: input.contactNumber,
    p_contact_name: input.contactName || null,
    p_content: input.content || null,
    p_media_url: input.mediaUrl ?? null,
    p_media_type: input.mediaType ?? null,
    p_reason: reason,
  });
  if (error || !data) {
    logEvent(`${input.logSource}_unrouted_record_failed`, {
      device_id: input.device.id,
      reason,
      error_code: error?.code ?? "no_id",
    });
    return null;
  }
  logEvent(`${input.logSource}_unrouted_recorded`, {
    device_id: input.device.id,
    reason,
    unrouted_id: data,
  });
  return data as string;
}

/**
 * CRM-13: "SAIR" sent to a chip without an agent is still an opt-out. It is
 * recorded against the chip's tenant; the message stays in the "Sem atendente"
 * queue. Never throws, like the queue itself.
 */
async function recordUnroutedInboundOptout(input: DispatchInboundMessageInput): Promise<void> {
  if (!isInboundOptoutRequest(input.content)) return;
  try {
    const result = await persistUnroutedInboundOptout(input.supabase, {
      deviceId: input.device.id,
      destination: input.contactNumber,
      content: input.content,
      source: input.logSource,
    });
    logEvent(`${input.logSource}_unrouted_optout_recorded`, {
      device_id: input.device.id,
      recorded: result?.recorded === true,
      reason: result?.reason ?? null,
    });
  } catch (error) {
    logEvent(`${input.logSource}_unrouted_optout_failed`, {
      device_id: input.device.id,
      error_code: (error as { code?: string } | null)?.code ?? "unknown",
    });
  }
}

/** O remetente é outro chip cadastrado na Eva? Em erro responde "não" (fluxo de antes). */
export async function isFromOwnEvaChip(
  supabase: SupabaseLike,
  deviceId: string,
  contactNumber: string,
): Promise<boolean> {
  const phone = canonicalPhone(contactNumber);
  if (!phone) return false;
  try {
    const { data, error } = await supabase
      .from("devices")
      .select("id")
      .eq("phone_number", phone)
      .neq("id", deviceId)
      .limit(1);
    return !error && Array.isArray(data) && data.length > 0;
  } catch {
    return false;
  }
}

async function isBlacklisted(
  supabase: SupabaseLike,
  userId: string,
  rawContact: string,
): Promise<boolean> {
  const { data, error } = await readBlacklistRows(supabase, { user_id: userId });
  if (error) throw error;

  return (data || []).some((row: { phone?: string | null }) =>
    blacklistPhoneMatches(row.phone, rawContact),
  );
}

export async function dispatchInboundMessage(
  input: DispatchInboundMessageInput,
): Promise<DispatchInboundMessageResult> {
  return dispatchInboundMessageAttempt(input, 0, null);
}

async function dispatchInboundMessageAttempt(
  input: DispatchInboundMessageInput,
  archivedRouteRetries: number,
  interception: InboundInterception | null,
): Promise<DispatchInboundMessageResult> {
  // MobiMedical pelo WhatsApp (flag eva.whatsapp_cadastro_chat): CPF, PIN, código e
  // nascimento saem do texto antes de o conteúdo ser gravado em qualquer lugar (mensagem,
  // conflito de rota ou entrada sem atendente) e antes de qualquer IA.
  const secure = async (): Promise<InboundInterception> => {
    interception ??= await interceptSensitiveInbound(input.supabase, {
      deviceId: input.device.id,
      contactNumber: input.contactNumber,
      content: input.content,
    });
    input = { ...input, content: interception.content };
    return interception;
  };
  // Yatta Aquecimento: tráfego do aquecimento (Automind ou pool) nunca vira lead, conversa nem
  // resposta de IA. Número novo num chip em aquecimento vai para "revisar": conversa e lead nascem
  // normalmente e só a IA espera o dono (ou o prazo). Com a flag eva.aquecimento_observado
  // desligada, vale a regra antiga. Checado antes de rota ou escrita; o LLM nunca roda aqui.
  if (archivedRouteRetries === 0) {
    const warm = await decideWarmupInbound(input.supabase, {
      deviceId: input.device.id,
      phone: input.contactNumber,
      direction: "in",
      text: input.content,
      externalId: input.externalMessageId,
    });
    if (warm.decision === "warmup") {
      logEvent(`${input.logSource}_warmup_message`, {
        device_id: input.device.id,
        reason: warm.reason,
      });
      return { body: { ok: true, skipped: true, reason: "warmup_pool_message" } };
    }
    if (warm.decision === "review" && warm.observedId) {
      input = { ...input, warmupReviewId: warm.observedId };
    }
  }
  const route = await resolveInboundRoute(input.supabase, input.device.id, input.contactNumber);

  if (route?.routing_conflict) {
    await secure();
    const conflictId = await enqueueRoutingConflict(input.supabase, input);
    logEvent(`${input.logSource}_routing_conflict`, {
      device_id: input.device.id,
      route_reason: route.route_reason ?? "conflict",
      conflict_id: conflictId,
    });
    return { body: { ok: true, queued: true, routing_conflict: true, conflict_id: conflictId } };
  }

  let conversation = route?.conversation_id
    ? await loadConversationById(input.supabase, route.conversation_id)
    : null;
  const existingMessage = await loadExistingInboundMessage(
    input.supabase,
    input.externalMessageId,
    input.device.id,
  );
  if (existingMessage?.conversation_id) {
    const existingConversation = await loadConversationById(
      input.supabase,
      existingMessage.conversation_id,
    );
    if (!existingConversation || !conversationMatchesInboundScope(existingConversation, input)) {
      logEvent(`${input.logSource}_inbound_scope_mismatch`, { device_id: input.device.id });
      return { body: { ok: true, skipped: true, reason: "inbound_scope_mismatch" } };
    }
    if (existingConversation.archived_at) {
      return {
        body: { ok: true, skipped: true, duplicate: true, reason: "conversation_history_archived" },
      };
    }
    conversation = existingConversation;
  }
  if (conversation?.archived_at) {
    // A reset may commit between route lookup and conversation lookup. This is
    // not a duplicate: no durable message exists yet, so never acknowledge a
    // fresh message as discarded. Re-resolve once, before any inbound writes.
    if (archivedRouteRetries === 0) return dispatchInboundMessageAttempt(input, 1, interception);
    // Both webhook transports map thrown errors to a non-2xx response. UAZAPI
    // batches do not propagate a per-message result.status, so throw here.
    throw new Error("conversation_history_reset_in_progress");
  }
  if (conversation && !conversationMatchesInboundScope(conversation, input)) {
    logEvent(`${input.logSource}_inbound_scope_mismatch`, { device_id: input.device.id });
    return { body: { ok: true, skipped: true, reason: "inbound_scope_mismatch" } };
  }

  let agentId = conversation?.agent_id ?? route?.agent_id ?? null;
  if (!agentId) {
    logEvent(`${input.logSource}_unroutable`, { device_id: input.device.id });
    await secure();
    const unroutedId = await recordUnroutedInbound(input, "no_route_agent");
    return { body: { ok: true, message: "No active agent", unrouted_id: unroutedId } };
  }

  let agent = await loadAgentById(input.supabase, agentId);
  if (!agent && conversation?.agent_id && conversation.agent_id !== agentId) {
    agentId = conversation.agent_id;
    agent = await loadAgentById(input.supabase, agentId);
  }
  if (!agent) {
    logEvent(`${input.logSource}_missing_agent`, { agent_id: agentId });
    await secure();
    const unroutedId = await recordUnroutedInbound(input, "missing_agent");
    return { body: { ok: true, message: "No active agent", unrouted_id: unroutedId } };
  }

  // A conversation that already carries its campaign link keeps it; the
  // worker re-proves that stored link by primary key on every message.
  const campaignLink =
    agent.type === "prospecting" && !(conversation?.campaign_id && conversation.blast_contact_id)
      ? await resolveCampaignReplyLink(input.supabase, {
          agentId: agent.id,
          deviceId: input.device.id,
          contactNumber: input.contactNumber,
        })
      : null;

  const blacklisted = await isBlacklisted(input.supabase, agent.user_id, input.contactNumber);
  if (blacklisted) {
    await closeBlacklistedConversations(input.supabase, {
      agentId: agent.id,
      deviceId: input.device.id,
      contactNumber: input.contactNumber,
    });
    logEvent(`${input.logSource}_blacklisted`, {
      agent_id: agent.id,
      device_id: input.device.id,
    });
    return { body: { ok: true, message: "Blacklisted" } };
  }

  if (!conversation) {
    if (agent.status !== "active") {
      logEvent(`${input.logSource}_inactive_agent`, {
        agent_id: agent.id,
        route_reason: route?.route_reason ?? "unknown",
      });
      await secure();
      const unroutedId = await recordUnroutedInbound(input, "inactive_agent");
      return { body: { ok: true, message: "No active agent", unrouted_id: unroutedId } };
    }

    conversation = await upsertConversation(input.supabase, {
      agentId: agent.id,
      deviceId: input.device.id,
      instanceName: input.instanceName,
      contactNumber: input.contactNumber,
      contactName: input.contactName,
      campaignLink,
    });
  } else if (
    campaignLink &&
    conversation.campaign_id === null &&
    conversation.blast_contact_id === null
  ) {
    const { data: linkedConversation, error: linkError } = await input.supabase
      .from("conversations")
      .update({
        campaign_id: campaignLink.campaignId,
        blast_contact_id: campaignLink.blastContactId,
      })
      .eq("id", conversation.id)
      .eq("agent_id", agent.id)
      .eq("device_id", input.device.id)
      .is("campaign_id", null)
      .is("blast_contact_id", null)
      .select(
        "id, empresa_id, agent_id, device_id, instance_name, contact_number, contact_name, status, agent_paused, is_waiting_reply, campaign_id, blast_contact_id",
      )
      .maybeSingle();
    if (linkError) throw linkError;
    if (linkedConversation) conversation = linkedConversation as ConversationRow;
  }

  if (!conversation) {
    throw new Error("Failed to resolve inbound conversation.");
  }

  if (
    input.contactName &&
    (!conversation.contact_name || conversation.contact_name === conversation.contact_number)
  ) {
    await updateConversationContactName(input.supabase, conversation.id, input.contactName);
    conversation.contact_name = input.contactName;
  }

  if (conversation.is_waiting_reply) {
    await clearWaitingReply(input.supabase, conversation.id);
    conversation.is_waiting_reply = false;
  }

  const secured = await secure();
  const stored = await insertOrReuseInboundMessage(input.supabase, {
    conversationId: conversation.id,
    content: input.content,
    externalMessageId: input.externalMessageId,
    deviceId: input.device.id,
    contactNumber: input.contactNumber,
    mediaUrl: input.mediaUrl,
    mediaType: input.mediaType,
  });

  if (stored.conversationId !== conversation.id) {
    const canonicalConversation = await loadConversationById(input.supabase, stored.conversationId);
    if (!canonicalConversation || !conversationMatchesInboundScope(canonicalConversation, input)) {
      logEvent(`${input.logSource}_inbound_scope_mismatch`, { device_id: input.device.id });
      return { body: { ok: true, skipped: true, reason: "inbound_scope_mismatch" } };
    }
    conversation = canonicalConversation;
    if (canonicalConversation.agent_id !== agent.id) {
      const canonicalAgent = await loadAgentById(input.supabase, canonicalConversation.agent_id);
      if (canonicalAgent) agent = canonicalAgent;
    }
  }

  if (!stored.duplicate) {
    await touchConversation(input.supabase, conversation.id);
  }

  // The value taken out of the text goes, sealed for 15 minutes, to the chat registration
  // step that asked for it. A failed seal only makes the step ask again.
  if (secured.sealed && !stored.duplicate) {
    const { error: sealError } = await input.supabase.rpc("eva_whatsapp_chat_seal", {
      p_message_id: stored.messageId,
      p_kind: secured.sealed.kind,
      p_value: secured.sealed.value,
    });
    if (sealError)
      logEvent(`${input.logSource}_chat_seal_failed`, { conversation_id: conversation.id });
  }

  // This must happen before an existing closed/paused state is returned and
  // before a durable agent job is enqueued.  Both Evolution and UAZAPI share
  // this path, so webhook retries use the same idempotency key and cannot
  // reach a provider as a farewell or an AI response. A bare "cancelar" from a
  // patient with a scheduled appointment goes to the appointment flow instead.
  // A bare "cancelar" during the chat registration cancels that registration (its own
  // step), never the marketing consent. "SAIR" still opts out.
  if (
    isInboundOptoutRequest(input.content) &&
    !(
      isBareCancelRequest(input.content) &&
      (secured.sessionActive || (await hasScheduledAppointment(input.supabase, conversation.id)))
    )
  ) {
    if (!conversation.empresa_id) {
      throw new Error("Inbound opt-out cannot be recorded without a tenant.");
    }
    await persistInboundOptout(input.supabase, {
      empresaId: conversation.empresa_id,
      conversationId: conversation.id,
      destination: input.contactNumber,
      content: input.content,
      source: input.logSource,
    });
    // SAIR must count against the originating piece, while the SQL function
    // deliberately records only the opt-out event and never creates a lead.
    await registerMessageVariationReply(input.supabase, stored.messageId, input);
    const { error: closeError } = await input.supabase
      .from("conversations")
      .update({ status: "closed", agent_paused: true, paused_by: "ai", is_waiting_reply: false })
      .eq("id", conversation.id)
      .eq("empresa_id", conversation.empresa_id);
    if (closeError) throw closeError;
    if (secured.sessionActive) {
      // Opt-out also stops the chat registration and erases its draft.
      const { error: cancelError } = await input.supabase.rpc("eva_whatsapp_chat_session_save", {
        p_conversation_id: conversation.id,
        p_patch: { cancel: true },
      });
      if (cancelError)
        logEvent(`${input.logSource}_chat_cancel_failed`, { conversation_id: conversation.id });
    }
    logEvent(`${input.logSource}_optout_recorded`, { conversation_id: conversation.id });
    return { body: { ok: true, skipped: true, reason: "optout", duplicate: stored.duplicate } };
  }

  // Revisar: a conversa fica pausada por humano e a mensagem segue para o CRM sem IA.
  const warmupHeld = input.warmupReviewId
    ? await holdWarmupReview(
        input.supabase,
        input.warmupReviewId,
        conversation.id,
        stored.messageId,
      )
    : false;
  if (warmupHeld) {
    await materializeCrmLeadForNewInboundMessage(input.supabase, stored.messageId, input);
    await registerMessageVariationReply(input.supabase, stored.messageId, input);
    logEvent(`${input.logSource}_warmup_review_held`, {
      agent_id: agent.id,
      conversation_id: conversation.id,
    });
    return {
      body: {
        ok: true,
        queued: false,
        warmup_review: true,
        duplicate: stored.duplicate,
      },
    };
  }

  if (STOPPED_CONVERSATION_STATUSES.has(conversation.status)) {
    return {
      body: {
        ok: true,
        skipped: true,
        reason: conversation.status,
        duplicate: stored.duplicate,
      },
    };
  }

  if (conversation.agent_paused || agent.status !== "active") {
    logEvent(`${input.logSource}_processing_skipped`, {
      agent_id: agent.id,
      conversation_id: conversation.id,
      reason: conversation.agent_paused ? "agent_paused" : "inactive_agent",
    });
    return {
      body: {
        ok: true,
        duplicate: stored.duplicate,
      },
    };
  }

  // Mensagem vinda de outro chip da Eva (resumo de transferência mandado para um
  // número que também é chip, ou dois agentes da Eva conversando): fica gravada
  // para o atendente ver na Inbox, mas não vira lead nem resposta de IA. Sem
  // isso os dois agentes respondiam um ao outro sem parar.
  if (await isFromOwnEvaChip(input.supabase, input.device.id, input.contactNumber)) {
    logEvent(`${input.logSource}_own_chip_message`, {
      agent_id: agent.id,
      conversation_id: conversation.id,
    });
    return {
      body: { ok: true, queued: false, own_chip: true, duplicate: stored.duplicate },
    };
  }

  // The materializer is idempotent by inbound message. Retry it even when a
  // webhook retry finds the durable message, otherwise a transient projection
  // error could permanently leave a real client outside the CRM.
  await materializeCrmLeadForNewInboundMessage(input.supabase, stored.messageId, input);
  await registerMessageVariationReply(input.supabase, stored.messageId, input);

  if (!(await isInboundReplyQueueAllowed(input.supabase, conversation.empresa_id))) {
    logEvent(`${input.logSource}_agent_reply_capture_only`, {
      agent_id: agent.id,
      conversation_id: conversation.id,
    });
    return {
      body: {
        ok: true,
        queued: false,
        capture_only: true,
        duplicate: stored.duplicate,
      },
    };
  }

  if (input.deferAgentMessageEnqueue) {
    logEvent(`${input.logSource}_agent_message_deferred`, {
      agent_id: agent.id,
      conversation_id: conversation.id,
      duplicate: stored.duplicate,
    });
    return {
      body: {
        ok: true,
        queued: false,
        deferred: true,
        duplicate: stored.duplicate,
        incoming_message_id: stored.messageId,
        conversation_id: conversation.id,
        agent_id: agent.id,
        device_id: conversation.device_id ?? input.device.id,
        trace_id: input.traceId ?? null,
      },
    };
  }

  const jobId = await enqueueInboundMessageJob(input.supabase, {
    incomingMessageId: stored.messageId,
    conversationId: conversation.id,
    agentId: agent.id,
    deviceId: conversation.device_id ?? input.device.id,
    traceId: input.traceId,
  });

  logEvent(`${input.logSource}_queued`, {
    agent_id: agent.id,
    conversation_id: conversation.id,
    job_id: jobId,
    route_reason: route?.route_reason ?? "unknown",
    duplicate: stored.duplicate,
  });

  return {
    body: {
      ok: true,
      queued: true,
      duplicate: stored.duplicate,
      job_id: jobId,
    },
  };
}
