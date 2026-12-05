import type { SupabaseClient } from "@supabase/supabase-js";
import { segmentOpeningMessages } from "../../../../supabase/functions/_shared/blast-segment-opening";
import {
  checkWhatsAppOnSend,
  shouldCheckWhatsAppOnSend,
  whatsAppCheckDecision,
} from "../../../../supabase/functions/_shared/whatsapp-check-on-send";
import {
  lintOpeningTemplates,
  MESSAGE_OPENING_INVALID,
  OPENING_MAX_CHARS,
  PAUSE_CODE_MESSAGE_INVALID,
  secondsUntilHardSendWindow,
} from "../../../../supabase/functions/_shared/blastCompliance";
import { canonicalPhone } from "../../../../supabase/functions/_shared/phone";
import {
  blastBackoffSeconds,
  pickWeightedBlastDevice,
  renderBlastMessage,
  type BlastPoolDevice,
} from "../blast-domain";
import {
  dispatchTextThroughProvider,
  normalizeWorkerProviderFailure,
  whatsappDispatchProvider,
  type OutboundDispatchProvider,
  type WhatsAppDevice,
} from "../provider-adapter";
import type { ClaimedEvaJob, EvaJobOutcome } from "../types";

type CampaignRow = {
  id: string;
  empresa_id: string;
  user_id: string;
  agent_id: string;
  status: string;
  interval_seconds: number;
  agents?: {
    agent_config?: Array<{
      first_prospecting_message: string | null;
      prospecting_messages: unknown;
      agent_persona_name: string | null;
      company_name: string | null;
    }> | null;
    pipelines?: { product_key: string | null } | Array<{ product_key: string | null }> | null;
  } | null;
};

type ContactRow = {
  id: string;
  campaign_id: string;
  phone: string;
  name: string | null;
  metadata: Record<string, unknown> | null;
  status: string;
  attempt_count: number;
  claimed_at: string | null;
  claim_token: string | null;
  queue_message_id: number | null;
  queue_lane: string | null;
  lead_id: string | null;
  cnpj_digits: string | null;
  destination_hash: string | null;
  provider_message_id: string | null;
  segmento?: string | null;
};

type WorkerPoolDevice = BlastPoolDevice & {
  last_health_check_at: string | null;
  provider_state: string | null;
};

type EffectBeginResult = {
  allowed: boolean;
  status: "started" | "confirmed" | "rejected" | "unknown";
  providerMessageId?: string | null;
  safeError?: string | null;
};

type DispatchAuthorization = {
  allowed: boolean;
  reason?: string;
};

type RpcInvoker = (
  name: string,
  args?: Record<string, unknown>,
) => PromiseLike<{ data: unknown; error: { message?: string } | null }>;

async function rpc<T>(db: SupabaseClient, name: string, args: Record<string, unknown>) {
  const invoke = db.rpc.bind(db) as unknown as RpcInvoker;
  const { data, error } = await invoke(name, args);
  if (error) throw new Error(error.message || `rpc_failed:${name}`);
  return data as T;
}

async function sha256Hex(value: string) {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value));
  return Array.from(new Uint8Array(digest), (byte) => byte.toString(16).padStart(2, "0")).join("");
}

function saoPauloDay() {
  return new Intl.DateTimeFormat("en-CA", { timeZone: "America/Sao_Paulo" }).format(new Date());
}

async function loadSafetyPolicy(db: SupabaseClient, campaignId: string) {
  try {
    const { data, error } = await db.rpc("eva_blast_safety_policy", {
      p_campaign_id: campaignId,
    });
    if (error || !data || typeof data !== "object") {
      return { enforce: false, openingMaxChars: OPENING_MAX_CHARS };
    }
    const policy = data as { enforce?: unknown; openingMaxChars?: unknown };
    return {
      enforce: policy.enforce === true,
      openingMaxChars: Number(policy.openingMaxChars) || OPENING_MAX_CHARS,
    };
  } catch {
    return { enforce: false, openingMaxChars: OPENING_MAX_CHARS };
  }
}

function agentConfig(campaign: CampaignRow) {
  return campaign.agents?.agent_config?.[0] ?? null;
}

// Product sold by the campaign (agent pipeline). An opt-out recorded for another
// product does not block it; one recorded for every product (null) always does.
function campaignProduct(campaign: CampaignRow): string | null {
  const pipeline = campaign.agents?.pipelines;
  const row = Array.isArray(pipeline) ? pipeline[0] : pipeline;
  return row?.product_key ?? null;
}

async function beginExternalEffect(
  db: SupabaseClient,
  contact: ContactRow,
  empresaId: string,
  attemptKey: string,
) {
  return rpc<EffectBeginResult>(db, "eva_external_effect_begin", {
    p_effect_type: "whatsapp_blast",
    p_aggregate_id: contact.id,
    p_empresa_id: empresaId,
    p_attempt_key: attemptKey,
  });
}

async function finishExternalEffect(
  db: SupabaseClient,
  contact: ContactRow,
  attemptKey: string,
  status: "confirmed" | "rejected" | "unknown",
  providerMessageId?: string | null,
  safeError?: string | null,
) {
  return rpc(db, "eva_external_effect_finish", {
    p_effect_type: "whatsapp_blast",
    p_aggregate_id: contact.id,
    p_attempt_key: attemptKey,
    p_status: status,
    p_provider_message_id: providerMessageId ?? null,
    p_safe_error: safeError ?? null,
  });
}

function claimedRecently(contact: ContactRow) {
  if (contact.status !== "processing" || !contact.claimed_at) return false;
  return new Date(contact.claimed_at).getTime() > Date.now() - 10 * 60 * 1000;
}

type QueueStateGuard =
  | {
      kind: "observed";
      status: string;
      claimToken: string | null;
      queueMessageId: number;
    }
  | {
      kind: "owned";
      claimToken: string;
      queueMessageId: number;
    };

function observedQueueState(contact: ContactRow, queueMessageId: number): QueueStateGuard {
  return {
    kind: "observed",
    status: contact.status,
    claimToken: contact.claim_token,
    queueMessageId,
  };
}

function ownedQueueState(claimToken: string, queueMessageId: number): QueueStateGuard {
  return { kind: "owned", claimToken, queueMessageId };
}

function guardQueueState(query: any, guard: QueueStateGuard) {
  let guarded = query.eq("queue_message_id", guard.queueMessageId);
  if (guard.kind === "owned") {
    return guarded.eq("status", "processing").eq("claim_token", guard.claimToken);
  }
  guarded = guarded.eq("status", guard.status);
  return guard.claimToken
    ? guarded.eq("claim_token", guard.claimToken)
    : guarded.is("claim_token", null);
}

async function updateQueueState(
  db: SupabaseClient,
  contactId: string,
  patch: Record<string, unknown>,
  guard: QueueStateGuard,
  clearQueue: boolean,
) {
  const update = clearQueue
    ? {
        ...patch,
        queued_at: null,
        queue_message_id: null,
        queue_lane: null,
        claimed_at: null,
        claim_token: null,
      }
    : patch;
  const { data, error } = await guardQueueState(
    db.from("blast_contacts").update(update).eq("id", contactId),
    guard,
  )
    .select("id")
    .maybeSingle();
  if (error) throw error;
  return Boolean(data);
}

async function clearQueueState(
  db: SupabaseClient,
  contactId: string,
  patch: Record<string, unknown>,
  guard: QueueStateGuard,
) {
  return updateQueueState(db, contactId, patch, guard, true);
}

async function releaseQueueClaim(
  db: SupabaseClient,
  contactId: string,
  patch: Record<string, unknown>,
  guard: QueueStateGuard,
) {
  return updateQueueState(
    db,
    contactId,
    { ...patch, claimed_at: null, claim_token: null },
    guard,
    false,
  );
}

async function recordHealth(
  db: SupabaseClient,
  deviceId: string,
  healthy: boolean,
  providerState: string,
  errorCode?: string | null,
  circuitSeconds = 0,
) {
  const { error } = await db.rpc("record_device_health", {
    p_device_id: deviceId,
    p_healthy: healthy,
    p_provider_state: providerState,
    p_error_code: errorCode ?? null,
    p_circuit_seconds: circuitSeconds,
  });
  if (error) throw error;
}

async function scheduleNext(db: SupabaseClient, campaign: CampaignRow) {
  await rpc(db, "eva_blast_schedule_next_contact", {
    p_campaign_id: campaign.id,
    p_delay_seconds: Math.max(5, Number(campaign.interval_seconds || 0)),
  });
}

async function reconcileCampaign(db: SupabaseClient, campaignId: string) {
  await rpc(db, "eva_blast_reconcile_campaign", { p_campaign_id: campaignId });
}

async function queueReconcile(
  send: (
    queueName: string,
    message: ClaimedEvaJob["message"],
    delaySeconds?: number,
  ) => Promise<void>,
  job: ClaimedEvaJob,
  contact: ContactRow,
) {
  await send(
    "eva_reconcile",
    {
      v: 1,
      job_type: "reconcile_delivery",
      empresa_id: job.message.empresa_id,
      aggregate_id: contact.id,
      correlation_id: crypto.randomUUID(),
      campaign_id: contact.campaign_id,
      created_at: new Date().toISOString(),
    },
    0,
  );
}

async function authorizeCampaignDispatch(
  db: SupabaseClient,
  contact: ContactRow,
  campaign: CampaignRow,
  claimToken: string,
) {
  return rpc<DispatchAuthorization>(db, "eva_campaign_dispatch_authorize", {
    p_campaign_kind: "whatsapp",
    p_campaign_id: campaign.id,
    p_delivery_id: contact.id,
    p_claim_token: claimToken,
  });
}

async function markUnknownAndPause(
  db: SupabaseClient,
  contact: ContactRow,
  campaign: CampaignRow,
  message: string,
  guard: QueueStateGuard,
  deviceId?: string | null,
) {
  const cleared = await clearQueueState(
    db,
    contact.id,
    {
      status: "delivery_unknown",
      sent_device_id: deviceId ?? null,
      error_message: message,
      next_attempt_at: null,
    },
    guard,
  );
  if (!cleared) return false;
  const { error } = await db
    .from("blast_campaigns")
    .update({ status: "paused", error_message: message })
    .eq("id", campaign.id);
  if (error) throw error;
  await reconcileCampaign(db, campaign.id);
  return true;
}

async function isSuppressed(
  db: SupabaseClient,
  empresaId: string,
  contact: ContactRow,
  canonical: string,
  product: string | null,
) {
  const forProduct = (query: any) =>
    product ? query.or(`product_key.is.null,product_key.eq.${product}`) : query;
  // `destination_hash` is a cached projection that legacy owners can still edit.
  // Suppression must be evaluated against the canonical destination that would
  // actually be handed to the provider, never that mutable cache.
  const destinationHash = await sha256Hex(canonical);
  const leadIds = new Set<string>();
  if (contact.lead_id) leadIds.add(contact.lead_id);
  const { data: identity, error: identityError } = await db
    .from("crm_lead_identities")
    .select("lead_id")
    .eq("empresa_id", empresaId)
    .eq("kind", "phone")
    .eq("canonical_value", canonical)
    .maybeSingle();
  if (identityError) throw identityError;
  if (identity?.lead_id) leadIds.add(identity.lead_id);

  if (leadIds.size) {
    const { count, error } = await forProduct(
      db
        .from("crm_contact_suppressions")
        .select("id", { count: "exact", head: true })
        .eq("empresa_id", empresaId)
        .eq("active", true)
        .in("channel", ["all", "whatsapp"])
        .in("lead_id", [...leadIds]),
    );
    if (error) throw error;
    if ((count ?? 0) > 0) return true;
  }

  const { count: hashCount, error: hashError } = await forProduct(
    db
      .from("crm_contact_suppressions")
      .select("id", { count: "exact", head: true })
      .eq("empresa_id", empresaId)
      .eq("active", true)
      .in("channel", ["all", "whatsapp"])
      .eq("destination_hash", destinationHash),
  );
  if (hashError) throw hashError;
  if ((hashCount ?? 0) > 0) return true;

  if (contact.cnpj_digits && /^\d{14}$/.test(contact.cnpj_digits)) {
    const { count, error } = await forProduct(
      db
        .from("crm_contact_suppressions")
        .select("id", { count: "exact", head: true })
        .eq("empresa_id", empresaId)
        .eq("active", true)
        .in("channel", ["all", "whatsapp"])
        .eq("cnpj_digits", contact.cnpj_digits),
    );
    if (error) throw error;
    if ((count ?? 0) > 0) return true;
  }

  if (!contact.destination_hash) {
    await db
      .from("blast_contacts")
      .update({ destination_hash: destinationHash })
      .eq("id", contact.id);
  }
  return false;
}

// null = banco indisponível (o chamador devolve o contato à fila, sem enviar).
async function isContactBlocked(
  db: SupabaseClient,
  empresaId: string,
  canonical: string,
  product: string | null,
): Promise<boolean | null> {
  let { data, error } = await db.rpc("eva_whatsapp_contact_blocked_for_product", {
    p_empresa_id: empresaId,
    p_phone: canonical,
    p_product_key: product,
  });
  if (error?.code === "PGRST202") {
    ({ data, error } = await db.rpc("eva_whatsapp_contact_blocked", {
      p_empresa_id: empresaId,
      p_phone: canonical,
    }));
  }
  if (error) return null;
  return data !== false;
}

async function isBlacklisted(db: SupabaseClient, userId: string, canonical: string) {
  // Page through it: one select stops at the Data API max_rows (1,000).
  for (let from = 0; from < 200_000; from += 1_000) {
    const { data, error } = await db
      .from("blacklist")
      .select("phone")
      .eq("user_id", userId)
      .order("id", { ascending: true })
      .range(from, from + 999);
    if (error) throw error;
    if ((data ?? []).some((row) => canonicalPhone(row.phone ?? "") === canonical)) return true;
    if ((data ?? []).length < 1_000) return false;
  }
  throw new Error("blacklist_too_large");
}

async function hasDuplicateSentContact(db: SupabaseClient, contact: ContactRow, canonical: string) {
  if (contact.destination_hash) {
    const { data, error } = await db
      .from("blast_contacts")
      .select("id,sent_device_id,provider_message_id")
      .eq("campaign_id", contact.campaign_id)
      .in("status", ["sent", "replied"])
      .eq("destination_hash", contact.destination_hash)
      .neq("id", contact.id)
      .limit(1)
      .maybeSingle();
    if (error) throw error;
    if (data) return data;
  }

  const { data, error } = await db
    .from("blast_contacts")
    .select("id,phone,sent_device_id,provider_message_id")
    .eq("campaign_id", contact.campaign_id)
    .in("status", ["sent", "replied"])
    .neq("id", contact.id)
    .limit(2000);
  if (error) throw error;
  return (data ?? []).find((row) => canonicalPhone(row.phone ?? "") === canonical) ?? null;
}

async function loadPool(db: SupabaseClient, campaign: CampaignRow): Promise<WorkerPoolDevice[]> {
  const { data: bindings, error } = await db
    .from("agent_devices")
    .select(
      "weight,daily_limit,lifecycle,devices(id,user_id,provider,instance_name,status,health_score,circuit_open_until,last_health_check_at,provider_state)",
    )
    .eq("agent_id", campaign.agent_id)
    .eq("lifecycle", "active");
  if (error) throw error;

  const boundDeviceRows = (bindings ?? [])
    .map((binding: any) => ({
      binding,
      device: Array.isArray(binding.devices) ? binding.devices[0] : binding.devices,
    }))
    .filter(({ device }) => Boolean(device));
  const boundDeviceIds = boundDeviceRows.map(({ device }) => device.id);
  const { data: assignments, error: assignmentError } =
    boundDeviceIds.length > 0
      ? await db
          .from("device_empresa_assignments")
          .select("device_id,product_key")
          .eq("empresa_id", campaign.empresa_id)
          .is("released_at", null)
          .in("device_id", boundDeviceIds)
      : { data: [], error: null };
  if (assignmentError) throw assignmentError;
  const { data: pipeline, error: pipelineError } = await db
    .from("agents")
    .select("pipelines(product_key)")
    .eq("id", campaign.agent_id)
    .maybeSingle();
  if (pipelineError) throw pipelineError;
  const product = Array.isArray((pipeline as any)?.pipelines)
    ? (pipeline as any).pipelines[0]?.product_key
    : (pipeline as any)?.pipelines?.product_key;
  const assignedDeviceIds = new Set(
    (assignments ?? [])
      .filter((assignment: any) => product && assignment.product_key === product)
      .map((assignment: any) => assignment.device_id),
  );
  // EVA inventory is company-scoped; a device creator user is not dispatch authority.
  // O número oficial (meta_cloud) nunca entra no rodízio de disparo em massa.
  const deviceRows = boundDeviceRows.filter(
    ({ device }) => assignedDeviceIds.has(device.id) && device.provider !== "meta_cloud",
  );
  const ids = deviceRows.map(({ device }) => device.id);
  const usage = new Map<string, number>();
  if (ids.length) {
    const { data, error: usageError } = await db
      .from("device_daily_usage")
      .select("device_id,sent_count")
      .in("device_id", ids)
      .eq("day", saoPauloDay());
    if (usageError) throw usageError;
    for (const row of data ?? []) usage.set(row.device_id, Number(row.sent_count ?? 0));
  }

  return deviceRows.map(({ binding, device }: any) => ({
    id: device.id,
    user_id: device.user_id,
    provider: String(device.provider ?? "evolution"),
    instance_name: device.instance_name,
    status: String(device.status),
    health_score: Number(device.health_score ?? 1),
    weight: Number(binding.weight ?? 1),
    daily_limit: Number(binding.daily_limit ?? 200),
    sent_today: usage.get(device.id) ?? 0,
    circuit_open_until: device.circuit_open_until,
    last_health_check_at: device.last_health_check_at,
    provider_state: device.provider_state,
  }));
}

type DeviceCredentialRow = {
  api_url: string | null;
  api_token: string | null;
  admin_token: string | null;
  instance_token: string | null;
};

async function hydrateDevice(db: SupabaseClient, device: WorkerPoolDevice) {
  const rows = await rpc<DeviceCredentialRow[]>(db, "get_device_credentials_for_service", {
    p_device_id: device.id,
  });
  const data = rows?.[0];
  if (!data?.api_url) return null;
  return {
    ...device,
    api_url: data.api_url,
    api_token: data.api_token,
    admin_token: data.admin_token,
    instance_token: data.instance_token,
  } satisfies WorkerPoolDevice & WhatsAppDevice;
}

async function chooseReservedDevice(
  db: SupabaseClient,
  campaign: CampaignRow,
  dispatchProvider: OutboundDispatchProvider,
) {
  const remaining = await loadPool(db, campaign);
  while (remaining.length) {
    const selected = pickWeightedBlastDevice(remaining) as WorkerPoolDevice | null;
    if (!selected) return null;
    remaining.splice(
      remaining.findIndex((item) => item.id === selected.id),
      1,
    );
    const device = await hydrateDevice(db, selected);
    if (!device) {
      await recordHealth(db, selected.id, false, "configuration", "missing_credentials", 60);
      continue;
    }

    const lastHealth = device.last_health_check_at
      ? new Date(device.last_health_check_at).getTime()
      : 0;
    if (Date.now() - lastHealth > 60_000 || device.provider_state !== "connected") {
      try {
        const health = await dispatchProvider.getInstanceStatus(device);
        if (health.status !== "connected") {
          await recordHealth(db, device.id, false, "disconnected", "instance_disconnected", 60);
          continue;
        }
        await recordHealth(db, device.id, true, "connected");
      } catch (error) {
        const failure = normalizeWorkerProviderFailure(error);
        await recordHealth(
          db,
          device.id,
          false,
          failure.category,
          failure.code ?? failure.category,
          failure.category === "rate_limit" ? 300 : 60,
        );
        continue;
      }
    }

    return device;
  }
  return null;
}

async function persistConfirmedMessage(
  db: SupabaseClient,
  campaign: CampaignRow,
  contact: ContactRow,
  device: WorkerPoolDevice & WhatsAppDevice,
  canonical: string,
  text: string,
  providerMessageId: string | null,
) {
  const { data: existing } = await db
    .from("conversations")
    .select("id")
    .eq("agent_id", campaign.agent_id)
    .eq("device_id", device.id)
    .eq("empresa_id", campaign.empresa_id)
    .eq("contact_number", canonical)
    .in("status", ["active", "paused"])
    .order("created_at", { ascending: false })
    .limit(1)
    .maybeSingle();

  let conversationId = existing?.id ?? null;
  if (conversationId) {
    const { error } = await db
      .from("conversations")
      .update({
        is_waiting_reply: true,
        status: "active",
        last_message_at: new Date().toISOString(),
        campaign_id: campaign.id,
        blast_contact_id: contact.id,
        ...(contact.name ? { contact_name: contact.name } : {}),
      })
      .eq("id", conversationId);
    if (error) throw error;
  } else {
    const { data: created, error } = await db
      .from("conversations")
      .insert({
        agent_id: campaign.agent_id,
        device_id: device.id,
        empresa_id: campaign.empresa_id,
        instance_name: device.instance_name,
        contact_number: canonical,
        contact_name: contact.name || canonical,
        status: "active",
        is_waiting_reply: true,
        last_message_at: new Date().toISOString(),
        campaign_id: campaign.id,
        blast_contact_id: contact.id,
      })
      .select("id")
      .single();
    if (error) throw error;
    conversationId = created.id;
  }

  if (providerMessageId) {
    const { count } = await db
      .from("messages")
      .select("id", { count: "exact", head: true })
      .eq("conversation_id", conversationId)
      .eq("evolution_message_id", providerMessageId);
    if ((count ?? 0) > 0) return;
  }
  const { error } = await db.from("messages").insert({
    conversation_id: conversationId,
    role: "assistant",
    content: text,
    evolution_message_id: providerMessageId,
  });
  if (error) throw error;
}

export function createBlastContactHandler(input: {
  db: SupabaseClient;
  sendQueue: (
    queueName: string,
    message: ClaimedEvaJob["message"],
    delaySeconds?: number,
  ) => Promise<void>;
  outboundMessagesEnabled: boolean;
  maxAttempts?: number;
  dispatchProvider?: OutboundDispatchProvider;
  /** Relógio da janela dura 8h–20h; os testes fixam a hora. */
  now?: () => Date;
}) {
  const maxAttempts = Math.max(1, input.maxAttempts ?? 6);
  const now = input.now ?? (() => new Date());
  const dispatchProvider = input.dispatchProvider ?? whatsappDispatchProvider;

  return async function handleBlastContact(
    job: ClaimedEvaJob,
    signal: AbortSignal,
  ): Promise<EvaJobOutcome> {
    if (!input.outboundMessagesEnabled) {
      return {
        kind: "retry",
        delaySeconds: 300,
        safeError: "Envio externo desabilitado no worker.",
      };
    }

    const { data: contactData, error: contactError } = await input.db
      .from("blast_contacts")
      .select(
        "id,campaign_id,phone,name,metadata,status,attempt_count,claimed_at,claim_token,queue_message_id,queue_lane,lead_id,cnpj_digits,destination_hash,provider_message_id,segmento",
      )
      .eq("id", job.message.aggregate_id)
      .maybeSingle();
    if (contactError) {
      return {
        kind: "retry",
        delaySeconds: 30,
        safeError: "Falha ao carregar contato do disparo.",
      };
    }
    const contact = contactData as ContactRow | null;
    if (!contact) return { kind: "dead_letter", safeError: "Contato do disparo não existe mais." };
    if (["sent", "replied", "cancelled", "error"].includes(contact.status)) return { kind: "ack" };
    if (contact.queue_message_id !== job.msg_id) return { kind: "ack" };
    if (claimedRecently(contact)) {
      return { kind: "retry", delaySeconds: 60, safeError: "Contato ainda possui claim recente." };
    }

    const { data: campaignData, error: campaignError } = await input.db
      .from("blast_campaigns")
      .select(
        "id,empresa_id,user_id,agent_id,status,interval_seconds,agents(agent_config(first_prospecting_message,prospecting_messages,agent_persona_name,company_name),pipelines(product_key))",
      )
      .eq("id", contact.campaign_id)
      .maybeSingle();
    if (campaignError || !campaignData) {
      return { kind: "retry", delaySeconds: 30, safeError: "Campanha indisponível." };
    }
    const campaign = campaignData as unknown as CampaignRow;
    // An unknown delivery is terminal until an explicit reconciliation resolves
    // it. A paused campaign must never turn it back into pending, or a stale
    // queued job could resend an externally ambiguous message.
    if (contact.status === "delivery_unknown") {
      await queueReconcile(input.sendQueue, job, contact);
      return { kind: "ack" };
    }

    if (campaign.status !== "running") {
      await clearQueueState(
        input.db,
        contact.id,
        { status: "pending" },
        observedQueueState(contact, job.msg_id),
      );
      return { kind: "ack" };
    }

    // Segmento pausado depois de o contato entrar na fila: volta a pending e não envia. Sem
    // conseguir ler o estado do segmento, tenta de novo depois (nunca envia às cegas).
    if (contact.segmento) {
      const { data: segmentState, error: segmentError } = await input.db
        .from("blast_campaign_segments")
        .select("status")
        .eq("campaign_id", contact.campaign_id)
        .eq("segmento", contact.segmento)
        .maybeSingle();
      if (segmentError) {
        return { kind: "retry", delaySeconds: 30, safeError: "Segmento indisponível." };
      }
      if (segmentState && (segmentState as { status?: string }).status !== "running") {
        await clearQueueState(
          input.db,
          contact.id,
          { status: "pending" },
          observedQueueState(contact, job.msg_id),
        );
        return { kind: "ack" };
      }
    }

    const { data: confirmedAttempt } = await input.db
      .from("blast_delivery_attempts")
      .select("provider_message_id,device_id")
      .eq("contact_id", contact.id)
      .eq("outcome", "confirmed")
      .order("created_at", { ascending: false })
      .limit(1)
      .maybeSingle();
    if (confirmedAttempt) {
      const cleared = await clearQueueState(
        input.db,
        contact.id,
        {
          status: "sent",
          sent_at: new Date().toISOString(),
          sent_device_id: confirmedAttempt.device_id,
          provider_message_id: confirmedAttempt.provider_message_id,
          error_message: "Mensagem confirmada anteriormente; reconciliação interna agendada.",
        },
        observedQueueState(contact, job.msg_id),
      );
      if (cleared) {
        await queueReconcile(input.sendQueue, job, contact);
        await scheduleNext(input.db, campaign);
        await reconcileCampaign(input.db, campaign.id);
      }
      return { kind: "ack" };
    }

    // Janela dura 8h–20h (Brasília), a mesma do blast-processor: nenhum disparo frio fora dela,
    // qualquer que seja a janela da campanha. Fora, nada é assumido: a mensagem volta para a fila
    // e reaparece depois das 8h, espalhada em até 5 minutos para não abrir o dia em rajada.
    const windowWaitSeconds = secondsUntilHardSendWindow(now());
    if (windowWaitSeconds > 0) {
      return {
        kind: "retry",
        delaySeconds: windowWaitSeconds + (Math.abs(Number(job.msg_id)) % 300),
        safeError: "Fora da janela de envio (8h às 20h, Brasília).",
      };
    }

    const claimToken = crypto.randomUUID();
    let claimQuery = input.db
      .from("blast_contacts")
      .update({
        status: "processing",
        claimed_at: new Date().toISOString(),
        claim_token: claimToken,
        attempt_count: Math.max(contact.attempt_count + 1, job.read_ct),
        last_attempt_at: new Date().toISOString(),
        error_message: null,
      })
      .eq("id", contact.id)
      .eq("queue_message_id", job.msg_id);
    if (contact.status === "processing") {
      claimQuery = claimQuery.lt("claimed_at", new Date(Date.now() - 10 * 60 * 1000).toISOString());
    } else {
      claimQuery = claimQuery.eq("status", "pending");
    }
    const { data: claimed, error: claimError } = await claimQuery.select("id").maybeSingle();
    if (claimError) {
      return { kind: "retry", delaySeconds: 15, safeError: "Falha ao assumir contato do disparo." };
    }
    if (!claimed)
      return { kind: "retry", delaySeconds: 30, safeError: "Contato possui claim concorrente." };

    const canonical = canonicalPhone(contact.phone);
    const suppressedByRegistry = await isSuppressed(
      input.db,
      campaign.empresa_id,
      contact,
      canonical,
      campaignProduct(campaign),
    );
    // Última barreira, igual à do blast-processor: preferência "não quero", cliente cancelado e
    // supressão por telefone/lead lidos pelo banco na hora do envio. Sem conseguir ler, não envia.
    const blockedByContactRule = suppressedByRegistry
      ? true
      : await isContactBlocked(input.db, campaign.empresa_id, canonical, campaignProduct(campaign));
    if (blockedByContactRule === null) {
      const released = await releaseQueueClaim(
        input.db,
        contact.id,
        { status: "pending" },
        ownedQueueState(claimToken, job.msg_id),
      );
      return released
        ? { kind: "retry", delaySeconds: 30, safeError: "Bloqueio do contato indisponível." }
        : { kind: "ack" };
    }
    if (blockedByContactRule) {
      const cleared = await clearQueueState(
        input.db,
        contact.id,
        {
          status: "cancelled",
          error_message: "Contato bloqueado ou descadastrado para WhatsApp.",
          next_attempt_at: null,
        },
        ownedQueueState(claimToken, job.msg_id),
      );
      if (cleared) {
        await scheduleNext(input.db, campaign);
        await reconcileCampaign(input.db, campaign.id);
      }
      return { kind: "ack" };
    }
    if (await isBlacklisted(input.db, campaign.user_id, canonical)) {
      const cleared = await clearQueueState(
        input.db,
        contact.id,
        {
          status: "error",
          error_message: "Número na blacklist.",
          next_attempt_at: null,
        },
        ownedQueueState(claimToken, job.msg_id),
      );
      if (cleared) {
        await scheduleNext(input.db, campaign);
        await reconcileCampaign(input.db, campaign.id);
      }
      return { kind: "ack" };
    }

    const duplicate = await hasDuplicateSentContact(input.db, contact, canonical);
    if (duplicate) {
      const cleared = await clearQueueState(
        input.db,
        contact.id,
        {
          status: "sent",
          sent_at: new Date().toISOString(),
          sent_device_id: duplicate.sent_device_id,
          provider_message_id: duplicate.provider_message_id,
          error_message: null,
          next_attempt_at: null,
        },
        ownedQueueState(claimToken, job.msg_id),
      );
      if (cleared) {
        await scheduleNext(input.db, campaign);
        await reconcileCampaign(input.db, campaign.id);
      }
      return { kind: "ack" };
    }

    // Contato de segmento com abertura própria usa a lista do segmento (blast_campaign_segments).
    let segmentMessages: string[] = [];
    if (contact.segmento) {
      const { data: segmentRows } = await input.db
        .from("blast_campaign_segments")
        .select("segmento,opening_messages")
        .eq("campaign_id", contact.campaign_id)
        .eq("segmento", contact.segmento);
      segmentMessages = segmentOpeningMessages(segmentRows, contact.segmento);
      // Mesma conferência do blast-processor: a abertura do segmento precisa ser curta e
      // identificar a empresa. Com a política segura ligada (enforce), pausa a campanha.
      if (segmentMessages.length > 0) {
        const config = agentConfig(campaign);
        const policy = await loadSafetyPolicy(input.db, campaign.id);
        const lint = lintOpeningTemplates(segmentMessages, {
          agentName: config?.agent_persona_name?.trim() || null,
          companyName: config?.company_name?.trim() || null,
          maxChars: policy.openingMaxChars,
        });
        if (!lint.ok) {
          if (policy.enforce) {
            await input.db
              .from("blast_campaigns")
              .update({
                status: "paused",
                pause_code: PAUSE_CODE_MESSAGE_INVALID,
                error_message: MESSAGE_OPENING_INVALID,
              })
              .eq("id", campaign.id)
              .eq("status", "running");
            await clearQueueState(
              input.db,
              contact.id,
              { status: "pending" },
              ownedQueueState(claimToken, job.msg_id),
            );
            return { kind: "ack" };
          }
          console.warn("blast_opening_lint_warning", {
            campaign_id: campaign.id,
            issues: lint.issues,
          });
        }
      }
    }
    const rendered = renderBlastMessage(agentConfig(campaign), contact, segmentMessages);
    if (!rendered) {
      const cleared = await clearQueueState(
        input.db,
        contact.id,
        {
          status: "error",
          error_message: "Agente sem mensagem de disparo configurada.",
          next_attempt_at: null,
        },
        ownedQueueState(claimToken, job.msg_id),
      );
      if (cleared) {
        await scheduleNext(input.db, campaign);
        await reconcileCampaign(input.db, campaign.id);
      }
      return { kind: "ack" };
    }

    if (signal.aborted) {
      const released = await releaseQueueClaim(
        input.db,
        contact.id,
        { status: "pending" },
        ownedQueueState(claimToken, job.msg_id),
      );
      return released
        ? { kind: "retry", delaySeconds: 15, safeError: "Worker interrompido antes do envio." }
        : { kind: "ack" };
    }

    const device = await chooseReservedDevice(input.db, campaign, dispatchProvider);
    if (!device) {
      const released = await releaseQueueClaim(
        input.db,
        contact.id,
        { status: "pending", error_message: null },
        ownedQueueState(claimToken, job.msg_id),
      );
      return released
        ? {
            kind: "retry",
            delaySeconds: 60,
            safeError: "Nenhum dispositivo saudável com capacidade disponível.",
          }
        : { kind: "ack" };
    }

    // Campanha com segmentos: contato sem confirmação de WhatsApp é checado agora, com o chip
    // escolhido (1 consulta por envio). Antes da reserva do chip, então nada a devolver.
    const { data: checkRow, error: checkReadError } = await input.db
      .from("blast_contacts")
      .select("whatsapp_check")
      .eq("id", contact.id)
      .maybeSingle();
    // Só a coluna inexistente (42703, worker antes da migration) deixa o contato seguir como
    // sempre. Qualquer outro erro de leitura devolve o contato e não envia.
    if (checkReadError && (checkReadError as { code?: string }).code !== "42703") {
      const released = await releaseQueueClaim(
        input.db,
        contact.id,
        { status: "pending", error_message: null },
        ownedQueueState(claimToken, job.msg_id),
      );
      return released
        ? { kind: "retry", delaySeconds: 60, safeError: "Checagem de WhatsApp indisponível." }
        : { kind: "ack" };
    }
    const whatsappCheck = checkReadError
      ? null
      : ((checkRow as { whatsapp_check?: string | null } | null)?.whatsapp_check ?? null);
    if (shouldCheckWhatsAppOnSend(whatsappCheck)) {
      const checkResult = await checkWhatsAppOnSend(device, canonical);
      try {
        await rpc(input.db, "eva_blast_contact_whatsapp_result", {
          p_contact_id: contact.id,
          p_result: checkResult,
          p_claim_token: claimToken,
        });
      } catch {
        const released = await releaseQueueClaim(
          input.db,
          contact.id,
          { status: "pending", error_message: null },
          ownedQueueState(claimToken, job.msg_id),
        );
        return released
          ? { kind: "retry", delaySeconds: 60, safeError: "Resultado da checagem indisponível." }
          : { kind: "ack" };
      }
      const decision = whatsAppCheckDecision(checkResult);
      if (decision !== "send") {
        // A RPC já decidiu o status; aqui só solta a fila deste contato.
        await input.db
          .from("blast_contacts")
          .update({
            queued_at: null,
            queue_message_id: null,
            queue_lane: null,
            claimed_at: null,
            claim_token: null,
          })
          .eq("id", contact.id)
          .eq("queue_message_id", job.msg_id);
        if (decision === "skip_missing") {
          // Sem WhatsApp não gastou envio: libera o próximo contato sem esperar o intervalo.
          await rpc(input.db, "eva_blast_schedule_next_contact", {
            p_campaign_id: campaign.id,
            p_delay_seconds: 0,
          });
          await reconcileCampaign(input.db, campaign.id);
        } else {
          await scheduleNext(input.db, campaign);
        }
        return { kind: "ack" };
      }
    }

    const effectAttemptKey = crypto.randomUUID();
    let effect: EffectBeginResult;
    try {
      effect = await beginExternalEffect(input.db, contact, campaign.empresa_id, effectAttemptKey);
    } catch {
      throw new Error("External effect lock unavailable");
    }
    if (!effect.allowed) {
      if (effect.status === "confirmed") {
        const cleared = await clearQueueState(
          input.db,
          contact.id,
          {
            status: "sent",
            sent_at: new Date().toISOString(),
            provider_message_id: effect.providerMessageId ?? contact.provider_message_id,
            error_message: "Efeito externo já confirmado; sincronização interna em reconciliação.",
            next_attempt_at: null,
          },
          ownedQueueState(claimToken, job.msg_id),
        );
        if (cleared) await queueReconcile(input.sendQueue, job, contact);
        return { kind: "ack" };
      }
      const markedUnknown = await markUnknownAndPause(
        input.db,
        contact,
        campaign,
        effect.safeError ||
          "Existe uma tentativa externa anterior sem confirmação segura; reenvio bloqueado.",
        ownedQueueState(claimToken, job.msg_id),
      );
      if (markedUnknown) await queueReconcile(input.sendQueue, job, contact);
      return { kind: "ack" };
    }
    const finalizeDeviceDispatch = async (
      outcome: "confirmed" | "rejected" | "unknown",
      providerMessageId?: string | null,
      safeError?: string | null,
    ) => {
      await finishExternalEffect(
        input.db,
        contact,
        effectAttemptKey,
        outcome,
        providerMessageId,
        safeError,
      );
      return rpc<{ finalized?: boolean }>(
        input.db,
        "eva_finalize_authorized_whatsapp_device_dispatch",
        { p_attempt_key: effectAttemptKey, p_outcome: outcome },
      );
    };

    let deviceDispatch: { allowed?: boolean; reason?: string };
    try {
      deviceDispatch = await rpc(input.db, "eva_reserve_authorized_whatsapp_device_dispatch", {
        p_empresa_id: campaign.empresa_id,
        p_campaign_id: campaign.id,
        p_delivery_id: contact.id,
        p_claim_token: claimToken,
        p_destination: canonical,
        p_attempt_key: effectAttemptKey,
        p_device_id: device.id,
      });
    } catch {
      await finalizeDeviceDispatch("rejected");
      const released = await releaseQueueClaim(
        input.db,
        contact.id,
        { status: "pending", error_message: null },
        ownedQueueState(claimToken, job.msg_id),
      );
      return released
        ? { kind: "retry", delaySeconds: 60, safeError: "Reserva autorizada indisponível." }
        : { kind: "ack" };
    }
    if (deviceDispatch?.allowed !== true) {
      await finalizeDeviceDispatch("rejected");
      const released = await releaseQueueClaim(
        input.db,
        contact.id,
        { status: "pending", error_message: null },
        ownedQueueState(claimToken, job.msg_id),
      );
      return released
        ? {
            kind: "retry",
            delaySeconds: 60,
            safeError: "Nenhum dispositivo saudável com capacidade disponível.",
          }
        : { kind: "ack" };
    }

    let dispatchAuthorization: DispatchAuthorization;
    try {
      // This is intentionally after the effect lock and immediately before the
      // provider boundary: a stale queued job must observe revocation, pause,
      // membership removal, or a lost claim before it can send.
      dispatchAuthorization = await authorizeCampaignDispatch(
        input.db,
        contact,
        campaign,
        claimToken,
      );
    } catch {
      await finalizeDeviceDispatch("rejected");
      const released = await clearQueueState(
        input.db,
        contact.id,
        { status: "pending", error_message: null },
        ownedQueueState(claimToken, job.msg_id),
      );
      return released
        ? {
            kind: "retry",
            delaySeconds: 60,
            safeError: "Autorização atual do despacho indisponível.",
          }
        : { kind: "ack" };
    }

    if (!dispatchAuthorization.allowed) {
      await finalizeDeviceDispatch("rejected");
      await clearQueueState(
        input.db,
        contact.id,
        { status: "pending", error_message: null },
        ownedQueueState(claimToken, job.msg_id),
      );
      return { kind: "ack" };
    }

    if (signal.aborted) {
      await finalizeDeviceDispatch("rejected");
      const released = await releaseQueueClaim(
        input.db,
        contact.id,
        { status: "pending" },
        ownedQueueState(claimToken, job.msg_id),
      );
      return released
        ? {
            kind: "retry",
            delaySeconds: 15,
            safeError: "Worker interrompido antes do provider.",
          }
        : { kind: "ack" };
    }

    let providerConfirmed = false;
    let providerMessageId: string | null = null;
    try {
      const result = await dispatchTextThroughProvider(
        dispatchProvider,
        device,
        canonical,
        rendered.text,
        {
          presenceDelayMs: 1_200,
          requestTimeoutMs: 15_000,
        },
      );

      // The provider has returned success. From this line onward the worker must never
      // choose a path that can resend this contact, even if persistence or shutdown fails.
      providerConfirmed = true;
      providerMessageId = result.messageId ?? null;
      await finalizeDeviceDispatch("confirmed", providerMessageId);

      const { error: attemptError } = await input.db.from("blast_delivery_attempts").insert({
        contact_id: contact.id,
        campaign_id: campaign.id,
        device_id: device.id,
        outcome: "confirmed",
        http_status: 200,
        provider_message_id: providerMessageId,
      });
      if (attemptError) throw attemptError;

      await persistConfirmedMessage(
        input.db,
        campaign,
        contact,
        device,
        canonical,
        rendered.text,
        providerMessageId,
      );
      await recordHealth(input.db, device.id, true, "connected");
      const cleared = await clearQueueState(
        input.db,
        contact.id,
        {
          status: "sent",
          sent_at: new Date().toISOString(),
          sent_device_id: device.id,
          provider_message_id: providerMessageId,
          error_message: null,
          next_attempt_at: null,
          metadata: {
            ...(contact.metadata ?? {}),
            message_variation_index: rendered.variationIndex,
          },
        },
        ownedQueueState(claimToken, job.msg_id),
      );
      if (cleared) {
        await scheduleNext(input.db, campaign);
        await reconcileCampaign(input.db, campaign.id);
      }
      return { kind: "ack" };
    } catch (error) {
      if (providerConfirmed) {
        const cleared = await clearQueueState(
          input.db,
          contact.id,
          {
            status: "sent",
            sent_at: new Date().toISOString(),
            sent_device_id: device.id,
            provider_message_id: providerMessageId,
            error_message: "Mensagem confirmada; sincronização interna incompleta.",
            next_attempt_at: null,
          },
          ownedQueueState(claimToken, job.msg_id),
        ).catch(() => false);
        if (cleared) {
          await queueReconcile(input.sendQueue, job, contact).catch(() => undefined);
          await scheduleNext(input.db, campaign).catch(() => undefined);
          await reconcileCampaign(input.db, campaign.id).catch(() => undefined);
        }
        return { kind: "ack" };
      }

      const failure = normalizeWorkerProviderFailure(error);
      if (failure.outcome === "unknown") {
        await finalizeDeviceDispatch("unknown", null, failure.safeMessage);
        await recordHealth(
          input.db,
          device.id,
          false,
          failure.category,
          failure.code ?? failure.category,
          failure.category === "rate_limit" ? 300 : 60,
        );
        await input.db.from("blast_delivery_attempts").insert({
          contact_id: contact.id,
          campaign_id: campaign.id,
          device_id: device.id,
          outcome: "unknown",
          http_status: failure.status,
          provider_code: failure.code,
          error_category: failure.category,
          safe_message: failure.safeMessage,
        });
        const markedUnknown = await markUnknownAndPause(
          input.db,
          contact,
          campaign,
          failure.safeMessage,
          ownedQueueState(claimToken, job.msg_id),
          device.id,
        );
        if (markedUnknown) await queueReconcile(input.sendQueue, job, contact);
        return { kind: "ack" };
      }

      await finalizeDeviceDispatch("rejected", null, failure.safeMessage);
      await recordHealth(
        input.db,
        device.id,
        false,
        failure.category,
        failure.code ?? failure.category,
        failure.category === "rate_limit" ? 300 : 60,
      );
      await input.db.from("blast_delivery_attempts").insert({
        contact_id: contact.id,
        campaign_id: campaign.id,
        device_id: device.id,
        outcome: "rejected",
        http_status: failure.status,
        provider_code: failure.code,
        error_category: failure.category,
        safe_message: failure.safeMessage,
      });

      if (failure.category === "rate_limit" || failure.category === "disconnected") {
        const delay = failure.category === "rate_limit" ? blastBackoffSeconds(job.read_ct) : 60;
        if (job.read_ct >= maxAttempts) {
          const cleared = await clearQueueState(
            input.db,
            contact.id,
            {
              status: "error",
              error_message: failure.safeMessage,
              next_attempt_at: null,
            },
            ownedQueueState(claimToken, job.msg_id),
          );
          if (cleared) {
            await scheduleNext(input.db, campaign);
            await reconcileCampaign(input.db, campaign.id);
            return { kind: "dead_letter", safeError: failure.safeMessage };
          }
          return { kind: "ack" };
        }
        const released = await releaseQueueClaim(
          input.db,
          contact.id,
          {
            status: "pending",
            error_message: failure.safeMessage,
            next_attempt_at: new Date(Date.now() + delay * 1000).toISOString(),
          },
          ownedQueueState(claimToken, job.msg_id),
        );
        return released
          ? { kind: "retry", delaySeconds: delay, safeError: failure.safeMessage }
          : { kind: "ack" };
      }

      const cleared = await clearQueueState(
        input.db,
        contact.id,
        {
          status: "error",
          error_message: failure.safeMessage,
          next_attempt_at: null,
        },
        ownedQueueState(claimToken, job.msg_id),
      );
      if (cleared) {
        await scheduleNext(input.db, campaign);
        await reconcileCampaign(input.db, campaign.id);
      }
      return { kind: "ack" };
    }
  };
}
