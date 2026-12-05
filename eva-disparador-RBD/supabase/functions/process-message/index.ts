import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import {
  createCrmLeadForTransfer,
  appendLeadHandoffNote,
  handoffConversationInsideEva,
  IN_EVA_HANDOFF_MESSAGE,
} from "../_shared/crmTransfer.ts";
import { getInstanceStatus, ProviderError } from "../_shared/whatsappProvider.ts";
import { canonicalPhone } from "../_shared/phone.ts";
import { leadIdFromTransfer, recordSalesHandoff } from "../_shared/sales-handoff-ledger.ts";
import { issueWhatsAppPortalHandoffLink } from "../_shared/whatsapp-portal-handoff.ts";
import { evaProposalReply } from "../_shared/eva-proposal-send.ts";
import {
  fetchRedactedLlmPayload,
  LLM_REQUEST_TIMEOUT_MS,
  LlmTimeoutError,
} from "../_shared/clinic-llm-boundary.ts";
import {
  assertWhatsAppDeliveryAllowed,
  deliverEphemeralAudioMessage,
  deliverMediaMessage,
  deliverTextMessage,
  recoverAgentJobDeliveries,
  agentJobDeliveryKey,
  type TransactionalDelivery,
} from "../_shared/messageDelivery.ts";
import { generateSpeechWithElevenLabs } from "../_shared/elevenlabs-tts.ts";
import {
  integrationSpendAllowed,
  spendKeyForLlmProvider,
} from "../_shared/integration-spend-gate.ts";
import {
  bytesToDataUrl,
  containsLink,
  dataUrlToBytes,
  findLibraryMatch,
  isGenericVoiceText,
  parseVoiceEconomySettings,
  parseVoiceLibraryItems,
  personalizedRemainder,
  sha256Hex,
  VOICE_LIBRARY_BUCKET,
  voiceTextKey,
  type VoiceLibraryItem,
} from "../_shared/voice-economy.ts";

// Biblioteca de áudios prontos por empresa (cinco minutos de cache por instância).
const voiceLibraryCache = new Map<string, { at: number; items: VoiceLibraryItem[] }>();
import * as mobmedical from "../_shared/mobmedical.ts";
import { clinicBookingMessage } from "../_shared/clinic-booking-message.ts";
import {
  containsCpfShapedValue,
  extractCpfConfirmationFromInboundMessage,
  issueWhatsAppVideoSession,
  redactCpfCandidatesInHistory,
  redactCpfCandidatesForModel,
} from "../_shared/clinic-whatsapp-video-session.ts";
import { detectConsultaIntent, resolveConsultaReply } from "../_shared/whatsapp-consulta.ts";
import {
  LEGACY_CLINIC_PROVIDER_EFFECTS,
  redirectLegacyClinicAction,
} from "../_shared/clinic-legacy-closure.ts";
import {
  parseWhatsAppPatientRegistrationHandoff,
  signPatientFirstAccessChallenge,
  whatsappPatientRegistrationHandoffCopy,
} from "../_shared/whatsapp-patient-registration.ts";
import {
  loadVendaPixChat,
  parsePlanCheckoutMarker,
  PLAN_CHECKOUT_PROMPT_ACTIVE,
  runWhatsAppChatTurn,
  startWhatsAppChatPlanCheckout,
  startWhatsAppChatRegistration,
  stripPlanCheckoutMarker,
  type ChatDeps,
} from "../_shared/whatsapp-chat-registration.ts";
import { createWhatsAppChatDeps } from "../_shared/whatsapp-chat-runtime.ts";
import { runConsultaTurn } from "../_shared/whatsapp-chat-consulta.ts";
import { hasCampaignReplyContext } from "../_shared/campaignReply.ts";
import { readBlacklistRows } from "../_shared/blacklist.ts";
import {
  hasScheduledAppointment,
  isBareCancelRequest,
  isConversationDisinterest,
  persistInboundOptout,
} from "../_shared/optout.ts";
import { createTelemetry, type EvaTelemetry } from "../_shared/telemetry.ts";
import {
  NATIVE_VOICE_SALES_CONTINUITY_PROMPT,
  NATIVE_VOICE_REPLY_STYLE_PROMPT,
  hasTranscribedAudio,
  normalizeAgentConversationHistory,
} from "../_shared/agent-conversation-context.ts";
import {
  ECONOMY_MODEL_HEADER,
  resolveEconomyOpenAiModel,
  withEconomyModelFallback,
  agentMaxTokens,
  DEFAULT_AGENT_MAX_TOKENS,
  EMPTY_LLM_REPLY_FALLBACK,
  outputTokenBudget,
  agentVoiceAllowed,
  loadAgentRuntime,
  resolveAgentOpenAiModel,
} from "../_shared/openai-economy.ts";
import {
  cacheFriendlyMessages,
  classifyTrivialMessage,
  EMPTY_ECONOMY_CONTEXT,
  extractUsage,
  type LlmUsageNumbers,
  memoryRecentCount,
  memorySystemMessage,
  messagesAfterSummary,
  promptCacheKey,
  RULE_THANKS_REPLY,
  SHORT_REPLY_INSTRUCTION,
  shortReplyMaxTokens,
  shouldRefreshSummary,
  splitHistoryForMemory,
  tokenCapExceeded,
} from "../_shared/llm-economy.ts";
import {
  loadLlmEconomyContext,
  recordLlmUsage,
  refreshConversationMemory,
} from "../_shared/llm-economy-store.ts";
import { mobimedicalPlanContextWithPlans } from "../_shared/mobimedical-plan-context.ts";
import {
  buildHandoffSummary,
  AUDIO_SAFE_REPLY,
  EMPTY_SALES_N2_PLAN,
  formatHandoffSummary,
  isUntranscribedAudio,
  outOfHoursBlock,
  pickContactName,
  planSalesN2Turn,
  profilePromptBlock,
  readLiveProfile,
  socialProofBlock,
} from "../_shared/sales-n2.ts";
import { loadConversationThreadIds } from "../_shared/conversation-thread.ts";
import { chipContinuityIdempotencyKey, routeReplyChip } from "../_shared/chip-router.ts";
import {
  decideSalesRoute,
  edenV2PromptBlock,
  isEdenV2Agent,
  looksLikeDiscountOffer,
} from "../_shared/eden-v2.ts";
import {
  formatSpecialtiesForAgent,
  liveSpecialtiesCache,
  normalizeSlots,
} from "../_shared/clinic-catalog.ts";
import { configuredPatientOrigin } from "../_shared/patient-origin.ts";
import {
  type AdLeadContext,
  type AdLeadTurnPlan,
  planAdLeadTurn,
} from "../_shared/ad-lead-script.ts";
import {
  applyForcedMarker,
  PRONTO_CPF_REQUEST_COPY,
  RECEPTIVE_STYLE_BLOCK,
} from "../_shared/receptive-sales-turn.ts";
import {
  planVendaAutonomaTurn,
  portalLinkLead,
  type VendaAutonomaContext,
} from "../_shared/venda-autonoma.ts";
import {
  PLATFORM_LLM_ENDPOINT,
  PLATFORM_LLM_MODEL,
  requirePlatformLlmKey,
} from "../_shared/platformLlm.ts";
import {
  corsHeaders as buildCorsHeaders,
  getAgentLlmCredential,
  getDeviceCredentials,
  handlePreflight,
  logEvent,
  requireGatewayVerifiedServiceRoleToken,
} from "../_shared/request-security.ts";
import { failureLogger, failureReason } from "../_shared/failure-log.ts";
import {
  consumeSignupLimits,
  createSelfSignupAuth,
  parseWhatsAppSignupMarker,
  runWhatsAppSignup,
  signupRateKeys,
  WHATSAPP_SIGNUP_PROMPT,
  whatsappSignupReply,
} from "../_shared/mobipedidos-self-signup.ts";

const normalizePhone = (value: string | null | undefined) => (value ?? "").replace(/\D/g, "");

class OpenAiRateLimitError extends Error {
  constructor(readonly providerCode: string | null) {
    super("OpenAI request rate limited");
  }
}

async function readSafeOpenAiError(response: Response): Promise<{
  code: string | null;
  type: string | null;
}> {
  const payload = await response.json().catch(() => null);
  const error =
    payload && typeof payload === "object" ? (payload as { error?: unknown }).error : null;
  const read = (value: unknown) =>
    typeof value === "string" && /^[a-z0-9_.-]{1,80}$/i.test(value) ? value : null;
  return {
    code: read((error as { code?: unknown } | null)?.code),
    type: read((error as { type?: unknown } | null)?.type),
  };
}

const buildTransferCandidates = (rawNumber: string) => {
  const digits = normalizePhone(rawNumber);
  const candidates = new Set<string>();

  const add = (value: string | null | undefined) => {
    const normalized = normalizePhone(value);
    if (normalized.length >= 10 && normalized.length <= 13) {
      candidates.add(normalized);
    }
  };

  const addBrazilianVariants = (nationalNumber: string, withCountryCode: boolean) => {
    if (nationalNumber.length !== 10 && nationalNumber.length !== 11) return;

    const ddd = nationalNumber.slice(0, 2);
    const local = nationalNumber.slice(2);
    const compose = (localNumber: string) =>
      withCountryCode ? `55${ddd}${localNumber}` : `${ddd}${localNumber}`;

    add(compose(local));

    if (local.length === 9 && local.startsWith("9")) {
      add(compose(local.slice(1)));
    }

    if (local.length === 8) {
      add(compose(`9${local}`));
    }
  };

  add(digits);

  if (digits.startsWith("55")) {
    const national = digits.slice(2);
    addBrazilianVariants(national, true);
    addBrazilianVariants(national, false);
  } else {
    addBrazilianVariants(digits, false);
    addBrazilianVariants(digits, true);
  }

  return Array.from(candidates);
};

const readTransferExistsFlag = (payloadText: string) => {
  try {
    const parsed = JSON.parse(payloadText);

    if (typeof parsed?.exists === "boolean") {
      return parsed.exists;
    }

    if (typeof parsed?.response?.message?.[0]?.exists === "boolean") {
      return parsed.response.message[0].exists;
    }
  } catch (_) {
    return null;
  }

  return null;
};

// Each non-2xx answer and each swallowed failure names a reason code in the
// function log (never the contact number, message text or name).
const fail = failureLogger("process-message");

serve(async (req) => {
  const corsHeaders = buildCorsHeaders(req);
  const preflight = handlePreflight(req);
  if (preflight) return preflight;

  try {
    await requireGatewayVerifiedServiceRoleToken(req);
    const supabase = createClient(
      Deno.env.get("SUPABASE_URL")!,
      Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
    );

    let conversation_id: string;
    let agent: any;
    let history: Array<{
      id?: string;
      role: string;
      content: string | null;
      created_at?: string | null;
    }>;
    let contact_number: string | null;
    let device_id: string | null;
    let contact_name: string | null;
    let empresa_id: string | null = null;
    let incomingWasAudio = false;
    let incomingMessageContent: string | null = null;
    let incomingMessageId: string | null = null;
    let forceTextOnlyReceptiveReply = false;
    let replyScope: "spontaneous" | "campaign" | null = null;
    const jobId = req.headers.get("x-eva-job-id");
    const inheritedTraceId = req.headers.get("x-eva-trace-id");
    let telemetry: EvaTelemetry | null = null;
    const agentRepliesEnabled =
      Deno.env.get("AGENT_REPLIES_ENABLED") === "true" ||
      req.headers.get("x-eva-agent-replies-enabled") === "true";

    if (jobId) {
      const { data: job, error: jobError } = await supabase
        .from("agent_message_jobs")
        .select("conversation_id, agent_id, device_id, incoming_message_id")
        .eq("id", jobId)
        .maybeSingle();
      if (jobError || !job?.conversation_id || !job.agent_id || !job.device_id) {
        fail(
          "process_message_job_invalid",
          jobError ? `job_error_${failureReason(jobError, "query")}` : "job_fields_missing",
          { status: 409, context: { job_id: jobId } },
        );
        return new Response(JSON.stringify({ error: "Job interno inválido" }), {
          status: 409,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        });
      }

      // Conversa por cliente: o agente lê a raiz e as conversas antigas mescladas nela.
      const threadConversationIds = await loadConversationThreadIds(supabase, job.conversation_id);
      const [agentResult, conversationResult, deviceResult, historyResult, incomingResult] =
        await Promise.all([
          supabase
            .from("agents")
            .select("id, user_id, status, type, prompt_compiled, llm_provider, llm_model")
            .eq("id", job.agent_id)
            .maybeSingle(),
          supabase
            .from("conversations")
            .select(
              "id, empresa_id, contact_number, contact_name, instance_name, status, agent_paused",
            )
            .eq("id", job.conversation_id)
            .maybeSingle(),
          supabase
            .from("devices")
            .select("id, instance_name")
            .eq("id", job.device_id)
            .maybeSingle(),
          supabase
            .from("messages")
            .select("id, role, content, created_at")
            .in("conversation_id", threadConversationIds)
            .not("content", "is", null)
            .neq("content", "")
            // The latest 50, not the first 50: past 50 messages an ascending
            // read left the newest turns (and the message being answered) out.
            .order("created_at", { ascending: false })
            .limit(50),
          job.incoming_message_id
            ? supabase
                .from("messages")
                .select("id, media_type, content")
                .eq("id", job.incoming_message_id)
                .maybeSingle()
            : Promise.resolve({ data: null, error: null }),
        ]);
      if (
        agentResult.error ||
        conversationResult.error ||
        deviceResult.error ||
        historyResult.error ||
        incomingResult.error ||
        !agentResult.data ||
        !conversationResult.data ||
        !deviceResult.data
      ) {
        fail(
          "process_message_context_unavailable",
          agentResult.error
            ? `agent_error_${failureReason(agentResult.error, "query")}`
            : conversationResult.error
              ? `conversation_error_${failureReason(conversationResult.error, "query")}`
              : deviceResult.error
                ? `device_error_${failureReason(deviceResult.error, "query")}`
                : historyResult.error
                  ? `history_error_${failureReason(historyResult.error, "query")}`
                  : incomingResult.error
                    ? `incoming_error_${failureReason(incomingResult.error, "query")}`
                    : !agentResult.data
                      ? "agent_missing"
                      : !conversationResult.data
                        ? "conversation_missing"
                        : "device_missing",
          { status: 409, context: { job_id: jobId } },
        );
        return new Response(JSON.stringify({ error: "Dados internos indisponíveis" }), {
          status: 409,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        });
      }

      conversation_id = conversationResult.data.id;
      agent = agentResult.data;
      history = [...(historyResult.data ?? [])].reverse();
      contact_number = conversationResult.data.contact_number;
      contact_name = conversationResult.data.contact_name;
      device_id = deviceResult.data.id;
      empresa_id = conversationResult.data.empresa_id;
      incomingWasAudio = incomingResult.data?.media_type === "audio";
      incomingMessageContent = incomingResult.data?.content ?? null;
      incomingMessageId = job.incoming_message_id ?? null;
      telemetry = await createTelemetry({
        supabase,
        empresaId: empresa_id,
        traceId: inheritedTraceId,
        component: "ai.llm.private",
        correlationId: jobId,
      });
      await telemetry.event("agent.context.ready", {
        attributes: { history_messages: history.length, provider: agent.llm_provider ?? "unknown" },
      });

      const campaignReplyContext =
        agent.type === "prospecting" && device_id && contact_number
          ? await hasCampaignReplyContext(supabase, {
              agentId: agent.id,
              deviceId: device_id,
              conversationId: conversation_id,
            })
          : false;

      if (
        !agentRepliesEnabled ||
        (agent.type !== "receptive" && !campaignReplyContext) ||
        agent.status !== "active" ||
        conversationResult.data.agent_paused === true ||
        conversationResult.data.status !== "active"
      ) {
        logEvent("process_message_job_skipped", {
          job_id: jobId,
          agent_id: agent.id,
          reason: !agentRepliesEnabled
            ? "agent_replies_disabled"
            : agent.type !== "receptive" && !campaignReplyContext
              ? "non_receptive_agent_without_campaign_context"
              : agent.status !== "active"
                ? "inactive_agent"
                : conversationResult.data.agent_paused
                  ? "conversation_paused"
                  : "conversation_not_active",
        });
        if (agentRepliesEnabled && agent.type !== "receptive" && !campaignReplyContext) {
          // Flag eva.alerta_chip_sem_agente: lead escreveu num chip sem agente receptivo e a
          // conversa seria perdida em silêncio. Só registra para o alerta da Diretoria; não
          // envia nada ao cliente, e uma falha aqui nunca muda a resposta deste job.
          try {
            await supabase.rpc("eva_chip_sem_agente_registrar", {
              p_device_id: device_id,
              p_conversation_id: conversation_id,
            });
          } catch (alertError) {
            logEvent("chip_sem_agente_register_failed", {
              job_id: jobId,
              error: alertError instanceof Error ? alertError.name : "unknown",
            });
          }
        }
        return new Response(JSON.stringify({ ok: true, skipped: true }), {
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        });
      }
      replyScope = campaignReplyContext ? "campaign" : "spontaneous";
      if (replyScope === "spontaneous" && incomingMessageId) {
        const { data: textOnly, error: textOnlyError } = await supabase.rpc(
          "eva_receptive_text_continuous_delivery_required",
          {
            p_device_id: device_id,
            p_agent_id: agent.id,
            p_conversation_id: conversation_id,
            p_incoming_message_id: incomingMessageId,
          },
        );
        // A Function may be rolled out immediately before the migration that
        // introduces this optional text-only policy. The legacy flow remains
        // governed until PostgREST exposes the new RPC; any later control
        // error fails closed rather than emitting a voice/media reply.
        if (textOnlyError && textOnlyError.code !== "PGRST202") throw textOnlyError;
        forceTextOnlyReceptiveReply = textOnly === true;
      }
    } else {
      const input = await req.json();
      conversation_id = input.conversation_id;
      agent = input.agent;
      history = input.history;
      contact_number = input.contact_number;
      device_id = input.device_id;
      contact_name = input.contact_name;
    }

    if (!agent?.prompt_compiled) {
      fail("process_message_refused", "agent_prompt_missing", {
        status: 400,
        context: { agent_id: agent?.id ?? null },
      });
      return new Response(JSON.stringify({ error: "No prompt configured" }), {
        status: 400,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }
    if (!contact_number) {
      fail("process_message_refused", "contact_unavailable", { status: 409 });
      return new Response(JSON.stringify({ error: "Contact number unavailable" }), {
        status: 409,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    let deliveryRetryGeneration = 0;
    if (jobId) {
      const recovered = await recoverAgentJobDeliveries(supabase, jobId);
      deliveryRetryGeneration = recovered.retryGeneration;
      if (recovered.terminal) {
        logEvent("agent_job_delivery_recovered", {
          job_id: jobId,
          recovered_messages: recovered.recovered,
        });
        return new Response(
          JSON.stringify({ ok: true, delivery_outcome: "previous_attempt_recovered" }),
          { headers: { ...corsHeaders, "Content-Type": "application/json" } },
        );
      }
    }

    const { data: agentFull } = await supabase
      .from("agents")
      .select(
        "id, user_id, name, type, status, restrictions, transfer_number, transfer_trigger, agent_config(qualification_questions, transfer_summary_template), agent_clinic_config(enabled, base_url, registration_link, portal_url, required_fields, scheduling_enabled, pronto_atendimento_enabled, magic_link_enabled, keep_open_after_account, free_trial_enabled, free_trial_tag_name, free_trial_days, free_trial_set_expiry, pricing_rules, sla_minutes)",
      )
      .eq("id", agent.id)
      .single();
    if (!agentFull) throw new Error("Agent not found");
    const campaignReplyAgent = jobId !== null && replyScope === "campaign";
    if (
      (agentFull.type !== "receptive" &&
        !(agentFull.type === "prospecting" && campaignReplyAgent)) ||
      agentFull.status !== "active"
    ) {
      logEvent("process_message_agent_state_changed", {
        job_id: jobId,
        agent_id: agentFull.id,
      });
      return new Response(JSON.stringify({ ok: true, skipped: true }), {
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }
    const llmApiKey = await getAgentLlmCredential(supabase, agent.id);

    const config = agentFull?.agent_config?.[0] || null;
    const clinicCfgRaw = (agentFull as any)?.agent_clinic_config;
    const clinicCfg = Array.isArray(clinicCfgRaw) ? clinicCfgRaw[0] || null : clinicCfgRaw || null;
    const schedulingEnabled = !!clinicCfg?.scheduling_enabled;
    const prontoEnabled = !!clinicCfg?.pronto_atendimento_enabled;
    const magicLinkEnabled = !!clinicCfg?.magic_link_enabled;
    let clinicFlowActive = false;
    const secureRegistrationUrl = [clinicCfg?.registration_link, clinicCfg?.portal_url]
      .map((value) => String(value ?? "").trim())
      .find((value) => /^https:\/\//i.test(value));
    let clinicApiOverride: { base: string; token: string } | undefined;
    if (LEGACY_CLINIC_PROVIDER_EFFECTS && clinicCfg?.enabled && clinicCfg?.base_url) {
      try {
        clinicApiOverride = mobmedical.getMedicalConfigFromEnv(String(clinicCfg.base_url));
      } catch (error) {
        logEvent("mobimedical_provider_config_unavailable", {
          agent_id: agent.id,
          error_type: error instanceof Error ? error.name : "unknown",
        });
      }
    }
    clinicFlowActive =
      LEGACY_CLINIC_PROVIDER_EFFECTS &&
      (schedulingEnabled || prontoEnabled) &&
      Boolean(clinicApiOverride);
    let device: any = null;

    const loadDevice = async (resolvedDeviceId: string) => {
      const { data: publicDevice } = await supabase
        .from("devices")
        .select(
          "id, provider, instance_name, status, provider_state, last_health_check_at, circuit_open_until",
        )
        .eq("id", resolvedDeviceId)
        .maybeSingle();
      if (!publicDevice) return null;
      const credentials = await getDeviceCredentials(supabase, resolvedDeviceId);
      return { ...publicDevice, ...credentials };
    };

    // 1) Prefer the device_id passed in the request (webhook already resolved it)
    if (device_id) {
      device = await loadDevice(device_id);
    }

    // 2) Fallback: read conversation.device_id (device that originated the conversation)
    if (!device) {
      const { data: conv } = await supabase
        .from("conversations")
        .select("device_id")
        .eq("id", conversation_id)
        .maybeSingle();
      if (conv?.device_id) {
        device = await loadDevice(conv.device_id);
      }
    }

    // 3) Fallback: first compatible binding when no conversation device exists.
    if (!device) {
      const { data: linked } = await supabase
        .from("agent_devices")
        .select("device_id, created_at")
        .eq("agent_id", agent.id)
        .in("lifecycle", ["active", "draining"])
        .order("created_at", { ascending: true })
        .limit(1);
      const first: any = linked?.[0];
      device = first?.device_id ? await loadDevice(first.device_id) : null;
    }

    if (!device) {
      fail("process_message_refused", "agent_device_missing", {
        status: 400,
        context: { agent_id: agent?.id ?? null },
      });
      return new Response(JSON.stringify({ error: "No device linked to agent" }), {
        status: 400,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    // Roteador de chips (flag eva.chips_roteador da empresa): a resposta sai do chip da
    // conversa enquanto ele está saudável e com cota; senão o banco passa a conversa para o
    // próximo chip saudável do grupo e a EVA avisa o cliente antes de responder. Com a flag
    // desligada (ou sem a migration) o chip não muda e o fluxo abaixo é o de sempre.
    let pendingChipContinuity: { message: string; deviceId: string } | null = null;
    const switchReplyChip = async (currentFailed: boolean) => {
      if (!conversation_id) return false;
      const route = await routeReplyChip(supabase, {
        conversationId: conversation_id,
        currentDeviceId: device.id,
        currentFailed,
      });
      if (!route?.switched || !route.deviceId) return false;
      const nextDevice = await loadDevice(route.deviceId);
      if (!nextDevice) return false;
      logEvent("process_message_chip_switched", {
        conversation_id,
        from_device_id: device.id,
        to_device_id: nextDevice.id,
        reason: route.reason,
      });
      device = nextDevice;
      device_id = nextDevice.id;
      pendingChipContinuity = route.continuityMessage
        ? { message: route.continuityMessage, deviceId: nextDevice.id }
        : null;
      return true;
    };
    await switchReplyChip(false);

    const recordDeviceHealth = async (
      healthy: boolean,
      providerState: string,
      errorCode: string | null,
      circuitSeconds: number,
    ) => {
      const { error } = await supabase.rpc("record_device_health", {
        p_device_id: device.id,
        p_healthy: healthy,
        p_provider_state: providerState,
        p_error_code: errorCode,
        p_circuit_seconds: circuitSeconds,
      });
      if (error) throw error;
    };

    // One retry on another chip of the pool when the router is on; otherwise the first
    // failure answers 503 exactly as before.
    for (let chipAttempt = 0; ; chipAttempt++) {
      let chipFailure: string | null = null;
      const circuitOpenUntil = device.circuit_open_until
        ? new Date(device.circuit_open_until).getTime()
        : 0;
      if (circuitOpenUntil > Date.now()) {
        chipFailure = "device_circuit_open";
      } else {
        try {
          const health = await getInstanceStatus(device);
          await recordDeviceHealth(
            health.diagnostic.canSend,
            health.diagnostic.providerStatus ?? health.diagnostic.state,
            health.diagnostic.canSend ? null : health.diagnostic.category,
            health.diagnostic.canSend ? 0 : 60,
          );
          if (!health.diagnostic.canSend) chipFailure = "device_unavailable";
        } catch (error) {
          const providerError = error instanceof ProviderError ? error : null;
          const category = providerError?.category ?? "unknown";
          await recordDeviceHealth(
            false,
            providerError?.providerStatus ?? "error",
            providerError?.code ?? category,
            category === "rate_limit" ? 300 : 60,
          ).catch(() => undefined);
          chipFailure = "device_health_check_failed";
        }
      }
      if (!chipFailure) break;
      if (chipAttempt >= 1 || !(await switchReplyChip(true))) {
        fail("process_message_chip_unavailable", chipFailure, {
          status: 503,
          context: { device_id: device.id, chip_attempt: chipAttempt },
        });
        return new Response(
          JSON.stringify({ error: chipFailure, error_code: "chip_unavailable" }),
          {
            status: 503,
            headers: { ...corsHeaders, "Content-Type": "application/json" },
          },
        );
      }
    }

    let deliverySequence = 0;
    const nextDeliveryKey = () =>
      jobId ? agentJobDeliveryKey(jobId, deliveryRetryGeneration, deliverySequence++) : null;
    let automaticSendBlocked = false;
    let automaticSendFailure: unknown;
    const registerProviderFailure = async (error: unknown) => {
      automaticSendBlocked = true;
      automaticSendFailure = error;
      const providerError = error instanceof ProviderError ? error : null;
      const category = providerError?.category ?? "unknown";
      await recordDeviceHealth(
        false,
        providerError?.providerStatus ?? "error",
        providerError?.code ?? category,
        category === "rate_limit" ? 300 : 60,
      ).catch(() => undefined);
    };

    // Chip trocado: o cliente recebe a mensagem de continuidade pelo número novo antes da
    // primeira resposta. A chave fica fora de agent:<job>: para que uma nova tentativa ainda
    // responda se só a continuidade tiver saído.
    const sendPendingChipContinuity = async (number: string) => {
      const continuity = pendingChipContinuity;
      if (!continuity || continuity.deviceId !== device.id || !conversation_id) return;
      pendingChipContinuity = null;
      await deliverTextMessage(
        {
          service: supabase,
          device,
          conversationId: conversation_id,
          agentId: agent.id,
          agentType: agentFull.type,
          replyScope,
          incomingMessageId,
          source: "agent",
          idempotencyKey: chipContinuityIdempotencyKey({
            jobId,
            conversationId: conversation_id,
            deviceId: device.id,
          }),
        },
        number,
        continuity.message,
      );
    };

    const sendAutomaticText = async (
      number: string,
      text: string,
      options: {
        source?: "agent" | "transfer" | "clinic_activation";
        persistMessage?: boolean;
        auditContent?: string | null;
        /** A refusal to a third-party destination must not quarantine replies to this chat. */
        isolateFailure?: boolean;
        /** Faixa transacional 1:1 (F7), ex.: troca_numero, para destino sem vínculo com a empresa. */
        transactional?: TransactionalDelivery | null;
      } = {},
    ) => {
      if (automaticSendBlocked) {
        throw automaticSendFailure ?? new Error("Automatic provider sends are quarantined");
      }
      try {
        await sendPendingChipContinuity(number);
        await telemetry?.event("provider.outbound.attempt", {
          attributes: { source: options.source ?? "agent" },
        });
        const delivery = await deliverTextMessage(
          {
            service: supabase,
            device,
            conversationId: conversation_id,
            agentId: agent.id,
            agentType: agentFull.type,
            replyScope,
            incomingMessageId,
            source: options.source ?? "agent",
            idempotencyKey: nextDeliveryKey(),
            persistMessage: options.persistMessage,
            auditContent: options.auditContent,
            ...(options.transactional ? { transactional: options.transactional } : {}),
          },
          number,
          text,
        );
        await telemetry?.event("provider.outbound.confirmed", {
          attributes: { source: options.source ?? "agent" },
        });
        return delivery;
      } catch (error) {
        if (!options.isolateFailure) await registerProviderFailure(error);
        throw error;
      }
    };

    const sendAutomaticMedia = async (
      number: string,
      mediaUrl: string,
      mediaType: string,
      caption: string,
    ) => {
      if (automaticSendBlocked) {
        throw automaticSendFailure ?? new Error("Automatic provider sends are quarantined");
      }
      try {
        await sendPendingChipContinuity(number);
        return await deliverMediaMessage(
          {
            service: supabase,
            device,
            conversationId: conversation_id,
            agentId: agent.id,
            agentType: agentFull.type,
            replyScope,
            incomingMessageId,
            source: "agent",
            idempotencyKey: nextDeliveryKey(),
          },
          number,
          mediaUrl,
          mediaType,
          caption,
        );
      } catch (error) {
        await registerProviderFailure(error);
        throw error;
      }
    };

    // Voz econômica: só responde em voz a quem mandou áudio. Se a resposta casa com a biblioteca,
    // sai o áudio pronto (custo zero de TTS) e só o dado personalizado vai em texto curto; senão gera
    // um áudio curto, dentro dos tetos da empresa. Bateu o teto, falhou ou tem dúvida: texto.
    const recordVoiceOutcome = async (
      kind: "library" | "generated" | "text",
      chars: number,
      libraryId?: string,
    ) => {
      try {
        await supabase.rpc("eva_voice_economy_record", {
          p_empresa_id: empresa_id,
          p_conversation_id: conversation_id,
          p_kind: kind,
          p_chars: chars,
          p_library_id: libraryId ?? null,
        });
      } catch {
        // O registro é só custo/teto; nunca derruba a resposta ao cliente.
      }
    };

    const loadVoiceLibrary = async (): Promise<VoiceLibraryItem[]> => {
      const cache = voiceLibraryCache;
      const hit = cache.get(String(empresa_id));
      if (hit && Date.now() - hit.at < 5 * 60_000) return hit.items;
      const { data, error } = await supabase.rpc("eva_voice_library_ready_list", {
        p_empresa_id: empresa_id,
      });
      if (error) return [];
      const items = parseVoiceLibraryItems(data);
      cache.set(String(empresa_id), { at: Date.now(), items });
      return items;
    };

    const downloadLibraryAudio = async (item: VoiceLibraryItem): Promise<string | null> => {
      try {
        const { data, error } = await supabase.storage
          .from(VOICE_LIBRARY_BUCKET)
          .download(item.path);
        if (error || !data) return null;
        const bytes = new Uint8Array(await data.arrayBuffer());
        if (bytes.byteLength === 0) return null;
        if (item.bytes && bytes.byteLength !== item.bytes) return null;
        if (item.audioSha256 && (await sha256Hex(bytes)) !== item.audioSha256) return null;
        return bytesToDataUrl(bytes);
      } catch {
        return null;
      }
    };

    // Entrega o áudio (da biblioteca ou recém-gerado) pelo mesmo caminho governado, com a continuidade
    // do chip antes do envio.
    const deliverVoiceAudio = async (number: string, audioDataUrl: string, spokenText: string) => {
      await sendPendingChipContinuity(number);
      return await deliverEphemeralAudioMessage(
        {
          service: supabase,
          device,
          conversationId: conversation_id,
          agentId: agent.id,
          agentType: agentFull.type,
          replyScope,
          incomingMessageId,
          source: "agent",
          idempotencyKey: nextDeliveryKey(),
          auditContent: spokenText,
        },
        number,
        audioDataUrl,
        spokenText,
      );
    };

    // Modelo, teto de tokens e voz do agente (tela de Agentes); sem configuração, o padrão econômico.
    const agentRuntime = await loadAgentRuntime(supabase, empresa_id, agent.id);
    const sendAutomaticReply = async (number: string, text: string) => {
      if (!jobId || !empresa_id || !incomingWasAudio || forceTextOnlyReceptiveReply) {
        return await sendAutomaticText(number, text);
      }
      if (!agentVoiceAllowed(agentRuntime)) {
        logEvent("agent_voice_reply_text_fallback", { conversation_id, reason: "agent_voice_off" });
        return await sendAutomaticText(number, text);
      }

      const { data: voicePolicy, error: voicePolicyError } = await supabase.rpc(
        "eva_voice_reply_resolve",
        { p_empresa_id: empresa_id, p_device_id: device.id },
      );
      if (voicePolicyError || voicePolicy?.enabled !== true) {
        logEvent("agent_voice_reply_text_fallback", {
          conversation_id,
          reason: voicePolicyError ? "policy_unavailable" : "policy_disabled",
        });
        return await sendAutomaticText(number, text);
      }

      const { data: settingsData } = await supabase.rpc("eva_voice_economy_settings_read", {
        p_empresa_id: empresa_id,
      });
      const economy = parseVoiceEconomySettings(settingsData);

      // 1. Biblioteca: áudio pronto + texto curto só com o dado personalizado.
      const match = findLibraryMatch(text, await loadVoiceLibrary(), economy.matchThreshold);
      if (match) {
        const audioDataUrl = await downloadLibraryAudio(match.item);
        if (audioDataUrl) {
          await assertWhatsAppDeliveryAllowed(
            {
              service: supabase,
              device,
              conversationId: conversation_id,
              agentId: agent.id,
              agentType: agentFull.type,
              replyScope,
              incomingMessageId,
              source: "agent",
              idempotencyKey: `agent:${jobId}:voice-preflight`,
            },
            number,
          );
          if (automaticSendBlocked) {
            throw automaticSendFailure ?? new Error("Automatic provider sends are quarantined");
          }
          let result;
          try {
            result = await deliverVoiceAudio(number, audioDataUrl, match.item.text);
          } catch (error) {
            await registerProviderFailure(error);
            throw error;
          }
          logEvent("agent_voice_reply_library", { conversation_id, score: match.score });
          await recordVoiceOutcome("library", match.item.text.length, match.item.id);
          const remainder = personalizedRemainder(text);
          if (remainder) await sendAutomaticText(number, remainder);
          return result;
        }
        logEvent("agent_voice_library_audio_unavailable", { conversation_id });
      }

      // 2. Sem biblioteca: link e dado do cliente só por texto; senão, áudio novo dentro do teto.
      if (containsLink(text)) {
        logEvent("agent_voice_reply_text_fallback", { conversation_id, reason: "contains_link" });
        return await sendAutomaticText(number, text);
      }
      const candidate = isGenericVoiceText(text);
      const { data: gate, error: gateError } = await supabase.rpc("eva_voice_economy_gate", {
        p_empresa_id: empresa_id,
        p_conversation_id: conversation_id,
        p_chars: text.trim().length,
        p_text_sha256: candidate ? await voiceTextKey(text) : null,
        p_candidate_text: candidate ? text.trim() : null,
      });
      if (gateError || gate?.allowed !== true) {
        const reason = gateError ? "economy_unavailable" : String(gate?.reason ?? "economy_cap");
        logEvent("agent_voice_reply_text_fallback", { conversation_id, reason });
        await recordVoiceOutcome("text", 0);
        return await sendAutomaticText(number, text);
      }

      // Limite de gasto (F14): ElevenLabs pausada = responde em texto.
      if (!(await integrationSpendAllowed(supabase, empresa_id, "elevenlabs"))) {
        logEvent("agent_voice_reply_text_fallback", {
          conversation_id,
          reason: "spend_limit_paused",
        });
        await recordVoiceOutcome("text", 0);
        return await sendAutomaticText(number, text);
      }

      // Do not spend an external TTS call when the canonical WhatsApp effect,
      // destination or reactive-reply guard is closed. Delivery rechecks the
      // same authority immediately before sending.
      await assertWhatsAppDeliveryAllowed(
        {
          service: supabase,
          device,
          conversationId: conversation_id,
          agentId: agent.id,
          agentType: agentFull.type,
          replyScope,
          incomingMessageId,
          source: "agent",
          idempotencyKey: `agent:${jobId}:voice-preflight`,
        },
        number,
      );

      const speech = await generateSpeechWithElevenLabs({
        idempotencyKey: `agent:${jobId}:tts`,
        text,
        voiceId: String(voicePolicy.voiceId ?? ""),
        modelId: String(voicePolicy.modelId ?? ""),
        outputFormat: String(voicePolicy.outputFormat ?? ""),
        maxTextChars: Math.min(
          Number(voicePolicy.maxTextChars ?? 600),
          Number(gate.maxChars ?? 600),
        ),
        networkAllowed: true,
        evaPlatformApiKey: Deno.env.get("ELEVENLABS_API_KEY"),
        zeroRetention: Deno.env.get("ELEVENLABS_ZERO_RETENTION_MODE") === "true",
      });
      if (speech.status !== "succeeded") {
        logEvent("agent_voice_reply_text_fallback", {
          conversation_id,
          reason: speech.reason,
        });
        await recordVoiceOutcome("text", 0);
        return await sendAutomaticText(number, text);
      }

      if (automaticSendBlocked) {
        throw automaticSendFailure ?? new Error("Automatic provider sends are quarantined");
      }
      try {
        const result = await deliverVoiceAudio(number, speech.audioDataUrl, text);
        logEvent("agent_voice_reply_accepted", {
          conversation_id,
          byte_length: speech.byteLength,
          model_id: speech.modelId,
          output_format: speech.outputFormat,
        });
        await recordVoiceOutcome("generated", text.trim().length);
        if (gate.promote === true) {
          // Resposta que se repetiu em N conversas: guarda o áudio (já pago) na biblioteca.
          try {
            const key = await voiceTextKey(text);
            const bytes = dataUrlToBytes(speech.audioDataUrl);
            const audioSha = await sha256Hex(bytes);
            const objectPath = `MOBIMEDICAL/auto_${key.slice(0, 16)}/${key}.ogg`;
            const { error: uploadError } = await supabase.storage
              .from(VOICE_LIBRARY_BUCKET)
              .upload(objectPath, bytes, { contentType: "audio/ogg", upsert: true });
            if (!uploadError) {
              await supabase.rpc("eva_voice_library_promote_generated", {
                p_text_sha256: key,
                p_text: text.trim(),
                p_audio_object_path: objectPath,
                p_audio_sha256: audioSha,
                p_audio_byte_length: speech.byteLength,
                p_voice_id: String(voicePolicy.voiceId ?? ""),
                p_voice_model: speech.modelId,
              });
              voiceLibraryCache.delete(String(empresa_id));
            }
          } catch {
            logEvent("agent_voice_library_promote_failed", { conversation_id });
          }
        }
        return result;
      } catch (error) {
        await registerProviderFailure(error);
        throw error;
      }
    };

    // --- BLACKLIST CHECK ---
    const contactCanonical13 = canonicalPhone(contact_number);

    const { data: blRows } = await readBlacklistRows<{ phone?: string | null }>(
      supabase,
      { user_id: agentFull?.user_id || agent.user_id },
      "id, phone",
    );

    const isBlacklisted = (blRows || []).some((b: any) => {
      return canonicalPhone(String(b.phone ?? "")) === contactCanonical13;
    });

    if (isBlacklisted) {
      logEvent("process_message_blacklisted", { conversation_id });
      await supabase
        .from("conversations")
        .update({ status: "closed", agent_paused: true, paused_by: "ai", is_waiting_reply: false })
        .eq("id", conversation_id);
      // Contato bloqueado não vira lead de vendedor (sem transfer-on-pause).
      return new Response(JSON.stringify({ ok: true, blocked: true, reason: "blacklisted" }), {
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    // --- Early return for already-transferred conversations ---
    const { data: convCheck } = await supabase
      .from("conversations")
      .select("status")
      .eq("id", conversation_id)
      .single();

    const checkedStatus = convCheck?.status;
    if (checkedStatus && ["transferred", "closed", "paused"].includes(checkedStatus)) {
      console.log(
        `Conversation ${conversation_id} status=${checkedStatus} — AI completely stopped`,
      );
      return new Response(JSON.stringify({ ok: true, skipped: true, reason: checkedStatus }), {
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    // --- MobiMedical pelo WhatsApp (flag eva.whatsapp_cadastro_chat) ---
    // Cadastro, PIN e pagamento seguem passos determinísticos, sem IA, antes da detecção de
    // desinteresse ("não" e "cancelar" são respostas de passo). CPF, PIN e nascimento já
    // chegaram tirados do texto pelo webhook. Flag desligada: enabled=false e nada muda.
    let whatsappChat: ChatDeps | null = null;
    let whatsappChatReminder: string | null = null;
    let incomingSealedCpf: string | null = null;
    if (jobId && incomingMessageId && empresa_id && clinicCfg?.enabled) {
      whatsappChat = createWhatsAppChatDeps(supabase);
      let chatTurn = await runWhatsAppChatTurn(whatsappChat, {
        conversationId: conversation_id,
        messageId: incomingMessageId,
        text: incomingMessageContent ?? "",
      });
      // Consulta pelo WhatsApp (passos determinísticos, sem IA): só quando o cadastro do chat não
      // respondeu e a flag está ligada.
      if (chatTurn.kind === "pass" && chatTurn.enabled) {
        const consulta = await runConsultaTurn(whatsappChat, {
          conversationId: conversation_id,
          text: incomingMessageContent ?? "",
          sealedCpf: chatTurn.unusedSealedCpf,
        });
        if (consulta) chatTurn = consulta;
      }
      if (chatTurn.kind === "pass") {
        if (!chatTurn.enabled) whatsappChat = null;
        incomingSealedCpf = chatTurn.unusedSealedCpf;
      } else if (chatTurn.kind === "llm") {
        whatsappChatReminder = chatTurn.reminder;
      } else {
        for (const message of chatTurn.messages) {
          // A destination is the registered WhatsApp of the account (the verification code
          // asked from another number): not a reply, so it goes as a governed send. If it
          // cannot go (guard, provider), the person is told and the step is restored: a code
          // that never arrived must not leave the chat silent or waiting for it.
          if (message.destination && chatTurn.deliveryFailure) {
            try {
              await sendAutomaticText(message.destination, message.text, {
                source: "clinic_activation",
                isolateFailure: true,
                ...(message.auditContent ? { auditContent: message.auditContent } : {}),
                ...(message.transactional ? { transactional: message.transactional } : {}),
              });
            } catch (error) {
              logEvent("whatsapp_chat_code_delivery_failed", {
                conversation_id,
                code: (error as { code?: string } | null)?.code ?? "unknown",
              });
              await whatsappChat
                .rpc("eva_whatsapp_chat_session_save", {
                  p_conversation_id: conversation_id,
                  p_patch: { touch: true, ...chatTurn.deliveryFailure.restore },
                })
                .catch(() => undefined);
              await sendAutomaticText(contact_number, chatTurn.deliveryFailure.text);
              break;
            }
            continue;
          }
          if (message.destination && message.transactional) {
            // Aviso da troca de número ao número novo: se não sair, vira alerta (evento), e a
            // conversa segue (a troca já foi feita e o número antigo já foi avisado aqui).
            try {
              await sendAutomaticText(message.destination, message.text, {
                source: "clinic_activation",
                isolateFailure: true,
                transactional: message.transactional,
                ...(message.auditContent ? { auditContent: message.auditContent } : {}),
              });
            } catch (error) {
              logEvent("whatsapp_chat_phone_change_notice_failed", {
                conversation_id,
                code: (error as { code?: string } | null)?.code ?? "unknown",
              });
              await whatsappChat
                .rpc("eva_phone_change_chat_notice_failed", { p_conversation_id: conversation_id })
                .catch(() => undefined);
            }
            continue;
          }
          await sendAutomaticText(message.destination ?? contact_number, message.text, {
            ...(message.destination ? { source: "clinic_activation" as const } : {}),
            ...(message.auditContent ? { auditContent: message.auditContent } : {}),
            ...(message.transactional ? { transactional: message.transactional } : {}),
          });
        }
        if (chatTurn.handoff) {
          const handoff = await handoffConversationInsideEva(
            supabase,
            conversation_id,
            async () => {},
          );
          logEvent("whatsapp_chat_human_handoff", { conversation_id, ok: handoff.ok });
        }
        return new Response(JSON.stringify({ ok: true, whatsapp_chat: true }), {
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        });
      }
    }

    const lastUserMsg = [...history].reverse().find((m: any) => m.role === "user");
    const msgLower = (lastUserMsg?.content || "")
      .toLowerCase()
      .normalize("NFD")
      .replace(/[\u0300-\u036f]/g, "")
      .trim();

    // --- DISINTEREST DETECTION (deterministic, before LLM) ---
    // Opt-out commands and polite refusals ("não quero", "não, obrigado") end
    // the conversation only as the whole message; inside a sentence ("não
    // quero gastar muito, quanto custa?") they go to the agent. See
    // isConversationDisinterest.
    // A bare "cancelar" with a scheduled appointment is handled by the
    // appointment reminder flow below, not as a marketing opt-out.
    // Mensagens picadas: o job de uma recusa ("não quero") não cede para a mensagem
    // seguinte (process-message-worker); aqui ela vale mesmo que não seja a última.
    const disinterestContent = [lastUserMsg?.content, incomingMessageContent].find((content) =>
      isConversationDisinterest(content),
    );
    const isAppointmentCancel =
      isBareCancelRequest(disinterestContent ?? lastUserMsg?.content) &&
      (await hasScheduledAppointment(supabase, conversation_id));
    const isDisinterest = !isAppointmentCancel && disinterestContent !== undefined;

    if (isDisinterest) {
      if (!empresa_id || !contact_number) {
        throw new Error("Inbound opt-out cannot be recorded without tenant and destination.");
      }
      logEvent("conversation_disinterest_detected", { conversation_id });
      await persistInboundOptout(supabase, {
        empresaId: empresa_id,
        conversationId: conversation_id,
        destination: contact_number,
        content: disinterestContent ?? "",
        source: "process-message",
      });

      await supabase
        .from("conversations")
        .update({ status: "closed", agent_paused: true, paused_by: "ai", is_waiting_reply: false })
        .eq("id", conversation_id)
        .eq("empresa_id", empresa_id);

      // Quem pediu para sair ou recusou não é passado a um vendedor: o transfer-on-pause
      // mandaria o resumo para o número de transferência e criaria lead no CRM.

      return new Response(JSON.stringify({ ok: true, action: "closed_disinterest" }), {
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    // --- APPOINTMENT REMINDER REPLY DETECTION ---
    let appointmentContext = "";
    {
      const { data: pendingAppts } = await supabase
        .from("appointments")
        .select("*")
        .eq("conversation_id", conversation_id)
        .eq("status", "scheduled")
        .gt("start_time", new Date().toISOString())
        .or("reminder_24h_status.eq.sent,reminder_2h_status.eq.sent")
        .order("start_time", { ascending: true })
        .limit(1);

      const appt = pendingAppts?.[0];
      if (appt && msgLower) {
        const confirmWords = [
          "sim",
          "confirmo",
          "confirmado",
          "confirmada",
          "ok",
          "okay",
          "estarei",
          "vou sim",
          "pode confirmar",
          "ta",
          "tá",
          "combinado",
          "perfeito",
          "claro",
          "positivo",
          "afirmativo",
          "blz",
          "beleza",
        ];
        const cancelWords = [
          "nao posso",
          "nao vou",
          "nao consigo",
          "remarcar",
          "cancelar",
          "cancela",
          "desmarcar",
          "preciso remarcar",
          "outro dia",
          "outro horario",
        ];

        const isConfirm = confirmWords.some(
          (w) =>
            msgLower === w ||
            msgLower.startsWith(w + " ") ||
            msgLower.endsWith(" " + w) ||
            msgLower.includes(" " + w + " "),
        );
        const isCancel = cancelWords.some((w) => msgLower.includes(w));

        if (isCancel) {
          await supabase.from("appointments").update({ status: "cancelled" }).eq("id", appt.id);
          appointmentContext = `\n\nCONTEXTO CRÍTICO: O paciente pediu para CANCELAR/REMARCAR o agendamento. O cancelamento já foi processado no sistema. Reconheça com empatia, confirme que o agendamento foi cancelado e informe que a equipe entrará em contato se quiser remarcar. Emita TRANSFER_LEAD.`;
        } else if (isConfirm) {
          const via = appt.reminder_2h_status === "sent" ? "2h" : "24h";
          await supabase
            .from("appointments")
            .update({
              status: "confirmed",
              confirmed_at: new Date().toISOString(),
              confirmed_via: via,
              reminder_24h_status:
                appt.reminder_24h_status === "pending" ? "skipped" : appt.reminder_24h_status,
              reminder_2h_status:
                appt.reminder_2h_status === "pending" ? "skipped" : appt.reminder_2h_status,
            })
            .eq("id", appt.id);
          appointmentContext = `\n\nCONTEXTO CRÍTICO: O paciente CONFIRMOU presença no agendamento. Agradeça brevemente, deseje uma boa consulta e encerre. NÃO faça mais perguntas.`;
        }
      }
    }

    let systemPrompt = agent.prompt_compiled;
    // Autocadastro de loja MobiPedidos pelo WhatsApp (flags eva.mobipedidos_self_signup e
    // eva.mobipedidos_self_signup_whatsapp, DESLIGADAS): só com as duas o agente oferece.
    // Função ausente ou erro: desligado, e nada muda.
    let mobipedidosSignupEnabled = false;
    if (empresa_id && contact_number) {
      try {
        const { data, error } = await supabase.rpc("eva_mobipedidos_signup_whatsapp_enabled", {
          p_empresa_id: empresa_id,
        });
        mobipedidosSignupEnabled = !error && data === true;
      } catch {
        mobipedidosSignupEnabled = false;
      }
    }
    if (mobipedidosSignupEnabled) systemPrompt += WHATSAPP_SIGNUP_PROMPT;
    // The catalog is resolved from this worker's verified conversation scope,
    // rather than from request JSON or cached agent copy. Errors fail closed.
    const planContext = await mobimedicalPlanContextWithPlans(supabase, agent.id, conversation_id);
    systemPrompt += planContext.text;
    const edenV2Enabled = isEdenV2Agent(agent.id, Deno.env.get("EVA_EDEN_V2_AGENT_IDS"));
    if (edenV2Enabled) systemPrompt += edenV2PromptBlock();
    // Frente 2 (eva.llm_prompt_cache): tudo até aqui é igual entre turnos.
    const stablePromptPrefix = systemPrompt;

    // Inject current date/time (America/Sao_Paulo) so the LLM never invents dates
    const nowBR = new Intl.DateTimeFormat("pt-BR", {
      timeZone: "America/Sao_Paulo",
      weekday: "long",
      day: "2-digit",
      month: "long",
      year: "numeric",
      hour: "2-digit",
      minute: "2-digit",
    }).format(new Date());
    systemPrompt += `\n\nDATA E HORA ATUAL (America/Sao_Paulo): ${nowBR}.\nNUNCA invente datas ou horários. Para agendamentos, use SOMENTE os valores que o sistema fornecer via mensagens [SYSTEM: ...].`;

    // Clean contact name: reject JIDs and pure-numeric strings
    // Nome: o do cadastro (lead) primeiro; o pushName do WhatsApp só se parecer nome de pessoa
    // (empresa como "Freemobi - Intermediação" não vira o nome com que a Eva chama o cliente).
    const { data: registeredLead } = await supabase
      .from("crm_leads")
      .select("name")
      .eq("conversation_id", conversation_id)
      .maybeSingle();
    const cleanContactName = pickContactName(
      (registeredLead as { name?: string } | null)?.name ?? null,
      contact_name,
    );

    const nameInstruction = cleanContactName
      ? `\n\nINFORMAÇÃO DO CONTATO:\nO nome do contato é "${cleanContactName}" (obtido automaticamente do WhatsApp). Use-o para personalizar, mas NÃO peça o nome — você já o tem.`
      : `\n\nINFORMAÇÃO DO CONTATO:\nO nome do contato não está disponível. NÃO faça perguntas para descobrir o nome — não é necessário para a qualificação.`;

    systemPrompt += nameInstruction;
    // A WhatsApp number is not a verified patient identity.  Until the
    // dedicated first-access journey is published, the model may only request
    // this deterministic, non-provisioning handoff. It must not claim an
    // account/password exists or offer an unusable login link.
    // A campaign (prospecting) agent gets the same handoff while it answers a
    // campaign reply; the RPC re-checks its active campaign reply scope.
    const campaignSalesHandoff = agentFull?.type === "prospecting" && campaignReplyAgent;
    let vendaPixChat = false;
    if ((agentFull?.type === "receptive" || campaignSalesHandoff) && clinicCfg?.enabled) {
      // Com eva.whatsapp_cadastro_chat ligada (C1) o cadastro e o PIX acontecem no próprio chat.
      systemPrompt += whatsappChat
        ? `\n\nCADASTRO MobiMedical PELO WHATSAPP: se a pessoa pedir para continuar o cadastro ou quiser contratar, NÃO peça nem repita CPF, PIN, data de nascimento, dados clínicos ou dados de pagamento por conta própria e NÃO diga que criou uma conta, senha ou acesso. Emita OPEN_EVA_PATIENT_REGISTRATION em uma linha isolada, no máximo uma vez na resposta. O sistema conduz o cadastro e o PIX aqui no chat, em passos fixos; não escreva link nem prometa ativação.`
        : `\n\nCADASTRO MobiMedical: se a pessoa pedir para continuar o cadastro, NÃO peça CPF, dados clínicos, senha ou dados de pagamento pelo WhatsApp e NÃO diga que criou uma conta, senha ou acesso. Emita OPEN_EVA_PATIENT_REGISTRATION em uma linha isolada, no máximo uma vez na resposta. O sistema enviará um link seguro e temporário do portal; não escreva link nem prometa ativação.`;
      // The receptive sales agent (SPIN) sells too: without this sentence it was
      // only told to use the marker when asked to "continue the registration".
      systemPrompt += whatsappChat
        ? ` Quando a pessoa (pessoa física ou MEI) aceitar a primeira consulta grátis ou quiser contratar um plano, use o mesmo marcador: o cadastro, a consulta grátis e o pagamento por PIX seguem aqui no chat. NÃO escreva o endereço do portal à mão.`
        : ` Quando a pessoa (pessoa física ou MEI) aceitar a primeira consulta grátis ou quiser contratar um plano, use o mesmo marcador: o link leva ao portal, onde ela faz o cadastro, a consulta grátis e, se quiser, contrata e paga. NÃO escreva o endereço do portal à mão.`;
      // Flag eva.venda_pix_chat (DESLIGADA): a IA leva ao PIX de um plano de tabela já escolhido.
      vendaPixChat = whatsappChat ? await loadVendaPixChat(whatsappChat, conversation_id) : false;
      if (vendaPixChat) systemPrompt += PLAN_CHECKOUT_PROMPT_ACTIVE;
    }
    if (hasTranscribedAudio(history)) {
      systemPrompt += NATIVE_VOICE_SALES_CONTINUITY_PROMPT;
    }
    if (incomingWasAudio) {
      systemPrompt += NATIVE_VOICE_REPLY_STYLE_PROMPT;
    }
    const historyContainsCpf = history.some((message) => containsCpfShapedValue(message.content));
    if (magicLinkEnabled) {
      const rowsToRedact = new Map<string, string>();
      for (const message of history) {
        if (message.id && containsCpfShapedValue(message.content)) {
          rowsToRedact.set(message.id, redactCpfCandidatesForModel(message.content ?? ""));
        }
      }
      if (
        incomingMessageId &&
        containsCpfShapedValue(incomingMessageContent) &&
        !rowsToRedact.has(incomingMessageId)
      ) {
        rowsToRedact.set(
          incomingMessageId,
          redactCpfCandidatesForModel(incomingMessageContent ?? ""),
        );
      }
      const redactionResults = await Promise.all(
        [...rowsToRedact].map(([id, content]) =>
          supabase.from("messages").update({ content }).eq("id", id),
        ),
      );
      if (redactionResults.some((result) => result.error)) {
        fail("process_message_context_unavailable", "cpf_redaction_failed", { status: 409 });
        return new Response(JSON.stringify({ error: "Dados internos indisponíveis" }), {
          status: 409,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        });
      }
    }
    // With the chat registration on, a CPF typed in the chat no longer stays in the text:
    // the webhook sealed it and the chat turn handed back the value no step used.
    let whatsappVideoCpfConfirmationTurn =
      magicLinkEnabled && containsCpfShapedValue(incomingSealedCpf ?? incomingMessageContent);
    if (magicLinkEnabled && (whatsappVideoCpfConfirmationTurn || historyContainsCpf)) {
      systemPrompt += `\n\nCONFIRMAÇÃO DE CPF PARA PRONTO ATENDIMENTO:\nA conversa contém [CPF OMITIDO PARA CONFERÊNCIA SEGURA]. Esse marcador significa apenas que um valor foi enviado para conferência; você não sabe se ele é correto. Emita SEND_MAGIC_LINK sozinho em uma linha quando a pessoa pedir o pronto atendimento, não repita o CPF e não declare identidade confirmada.`;
    }
    // Roteamento determinístico da mensagem do cliente no agente de venda da
    // MobiMedical (_shared/receptive-sales-turn.ts): pronto atendimento vai à
    // conferência de CPF e não à venda (#739), quem não é paciente recebe o
    // link do portal, conta grande vai ao consultor e quem quer comprar
    // recebe o link sem mais perguntas.
    let receptiveTurn: AdLeadTurnPlan | null = null;
    let vendaAutonomaOn = false;
    let vendaAutonomaReply: string | null = null;
    let vendaAutonomaCtx: VendaAutonomaContext | null = null;
    if ((agentFull?.type === "receptive" || campaignSalesHandoff) && clinicCfg?.enabled) {
      const lastUserIndex = history.map((m) => m.role).lastIndexOf("user");
      const beforeCurrent = lastUserIndex >= 0 ? history.slice(0, lastUserIndex) : history;
      const currentMessage = incomingMessageContent ?? lastUserMsg?.content ?? "";
      // Lead de anúncio ou landing page (flag eva.ad_lead_approach): roteiro curto sobre o
      // mesmo funil. Sem flag ou sem abertura registrada o RPC devolve null e nada muda.
      const { data: adLeadData, error: adLeadError } = await supabase.rpc("eva_ad_lead_context", {
        p_conversation: conversation_id,
      });
      if (adLeadError) logEvent("ad_lead_context_unavailable", { conversation_id });
      const adLead = adLeadError ? null : ((adLeadData as AdLeadContext | null) ?? null);
      receptiveTurn = planAdLeadTurn(
        {
          message: currentMessage,
          previousAssistant:
            [...beforeCurrent].reverse().find((m) => m.role === "assistant")?.content ?? null,
          earlierUserMessages: beforeCurrent.filter((m) => m.role === "user").map((m) => m.content),
          messageHasCpf: containsCpfShapedValue(currentMessage),
        },
        { clinicEnabled: true, prontoEnabled, magicLinkEnabled },
        adLead,
      );
      // Escala S3 (flag eva.venda_autonoma_mei, OFF): roteiro de venda sem vendedor para MEI e
      // pessoa física. Flag desligada ou leitura com erro = contexto null = nada muda.
      const { data: vendaData, error: vendaError } = await supabase.rpc(
        "eva_venda_autonoma_context",
        { p_conversation: conversation_id },
      );
      if (vendaError) logEvent("venda_autonoma_context_unavailable", { conversation_id });
      vendaAutonomaOn = !vendaError && !!(vendaData as VendaAutonomaContext | null)?.enabled;
      if (vendaAutonomaOn) vendaAutonomaCtx = vendaData as VendaAutonomaContext;
      if (vendaAutonomaOn) {
        const { data: vendaLead } = await supabase
          .from("conversations")
          .select("lead_data")
          .eq("id", conversation_id)
          .maybeSingle();
        const venda = planVendaAutonomaTurn(
          receptiveTurn,
          {
            message: currentMessage,
            previousAssistant:
              [...beforeCurrent].reverse().find((m) => m.role === "assistant")?.content ?? null,
            earlierUserMessages: beforeCurrent
              .filter((m) => m.role === "user")
              .map((m) => m.content),
            leadData: {
              ...((vendaLead?.lead_data as Record<string, unknown>) || {}),
              ...receptiveTurn.leadFields,
            },
            plans: planContext.plans,
            contactFirstName: cleanContactName,
            incomingWasAudio,
            // Cadastro e PIX pelo chat (C1/C2) quando eva.whatsapp_cadastro_chat está ligada
            // nesta conversa; senão a venda segue pelo link do portal.
            chat: whatsappChat !== null,
          },
          vendaData as VendaAutonomaContext,
        );
        receptiveTurn = {
          ...venda.turn,
          leadFields: { ...venda.turn.leadFields, ...(venda.leadFields ?? {}) },
        };
        vendaAutonomaReply = venda.templateReply;
        logEvent("venda_autonoma_turn", {
          conversation_id,
          stage: venda.stage,
          template: Boolean(venda.templateReply),
        });
      }
      systemPrompt += RECEPTIVE_STYLE_BLOCK + receptiveTurn.promptBlock;
      logEvent("receptive_turn_routed", {
        conversation_id,
        intent: receptiveTurn.intent,
        forced_marker: receptiveTurn.forcedMarker,
        transfer_reason: receptiveTurn.transferReason,
        ad_lead_stage: receptiveTurn.adLeadStage,
        ad_lead_variant: adLead?.variant ?? null,
      });
    }
    if (appointmentContext) systemPrompt += appointmentContext;

    if (agentFull?.type === "prospecting") {
      const userMessages = history.filter((m: any) => m.role === "user");
      if (userMessages.length === 1) {
        systemPrompt += `\n\nINSTRUÇÃO PARA ESTA RESPOSTA:
O lead acabou de responder sua mensagem de disparo pela primeira vez.
Responda de forma natural e calorosa, mostrando que leu a resposta dele.
Demonstre interesse genuíno antes de iniciar as perguntas de qualificação.
Não comece com "Que ótimo!" ou "Perfeito!" — seja mais natural e específico à resposta dele.`;
      }
    }
    // Frente 2: economias de token, cada uma atrás da sua flag (todas OFF).
    const economy = jobId
      ? await loadLlmEconomyContext(supabase, empresa_id, conversation_id)
      : EMPTY_ECONOMY_CONTEXT;
    const economies: string[] = [];
    const usageBase = {
      empresaId: empresa_id,
      conversationId: conversation_id,
      agentId: agent.id,
      deviceId: device_id,
      jobId,
      incomingMessageId,
    };
    const capExceeded = tokenCapExceeded(economy);
    if (capExceeded) economies.push("teto_tokens");
    const shortReplyTokens = shortReplyMaxTokens(economy.flags, capExceeded);
    const maxOutputTokens = agentMaxTokens(agentRuntime, shortReplyTokens);
    if (shortReplyTokens !== null) {
      systemPrompt += SHORT_REPLY_INSTRUCTION;
      economies.push("respostas_curtas");
    }

    // Escala S3: resposta pronta do roteiro de venda sem vendedor (preço, link, retomada).
    let ruleReply: string | null = vendaAutonomaReply;
    if (vendaAutonomaReply) economies.push("venda_autonoma_template");
    // Rodada N2 (flags eva.vendas_*, todas OFF): biblioteca de objeções, simulador de
    // preço e respostas fixas. Preço só da lista oficial (planContext.plans).
    let salesN2 = EMPTY_SALES_N2_PLAN;
    if (
      receptiveTurn &&
      (economy.flags.objecoes || economy.flags.simuladorPreco || economy.flags.templatesFixos)
    ) {
      let leadDataNow: Record<string, unknown> = {};
      if (economy.flags.simuladorPreco || economy.flags.templatesFixos) {
        const { data: leadRow } = await supabase
          .from("conversations")
          .select("lead_data")
          .eq("id", conversation_id)
          .maybeSingle();
        leadDataNow = (leadRow?.lead_data as Record<string, unknown>) || {};
      }
      salesN2 = planSalesN2Turn({
        flags: economy.flags,
        intent: receptiveTurn.intent,
        forcedMarker: receptiveTurn.forcedMarker,
        message: incomingMessageContent ?? lastUserMsg?.content ?? "",
        leadData: { ...leadDataNow, ...receptiveTurn.leadFields },
        plans: planContext.plans,
        incomingWasAudio,
      });
      if (!vendaAutonomaOn && salesN2.replacesGenericObjection && receptiveTurn.promptBlock) {
        systemPrompt = systemPrompt.replace(receptiveTurn.promptBlock, "");
      }
      // Com a venda autônoma o roteiro já traz a objeção aprovada e o preço da tabela.
      if (!vendaAutonomaOn) systemPrompt += salesN2.objectionBlock + salesN2.simulationBlock;
      economies.push(...salesN2.economies.filter((e) => e !== "template_fixo"));
      if (salesN2.templateReply && !ruleReply) {
        ruleReply = salesN2.templateReply;
        economies.push("template_fixo");
        logEvent("sales_template_reply", {
          conversation_id,
          intent: receptiveTurn.intent,
        });
      }
    }
    // Trem 47 (F13), cada item atrás da sua flag (todas OFF = conversa igual a hoje).
    if (economy.flags.audioSeguro && !ruleReply) {
      const content = incomingMessageContent ?? lastUserMsg?.content ?? "";
      if (isUntranscribedAudio(incomingWasAudio, content)) {
        ruleReply = AUDIO_SAFE_REPLY;
        forceTextOnlyReceptiveReply = true;
        economies.push("audio_seguro");
        logEvent("sales_audio_untranscribed_safe_reply", { conversation_id });
      }
    }
    if (!ruleReply && receptiveTurn && !vendaAutonomaOn) {
      if (economy.flags.provaSocial) {
        systemPrompt += socialProofBlock({
          enabled: true,
          intent: receptiveTurn.intent,
          message: incomingMessageContent ?? lastUserMsg?.content ?? "",
          priorAssistantTexts: history
            .filter((m: any) => m.role === "assistant")
            .map((m: any) => String(m.content ?? "")),
        });
      }
      if (economy.flags.perfilVivo) {
        const { data: profileRow } = await supabase
          .from("conversations")
          .select("lead_data")
          .eq("id", conversation_id)
          .maybeSingle();
        systemPrompt += profilePromptBlock(
          readLiveProfile((profileRow?.lead_data as Record<string, unknown>) || {}),
        );
      }
    }
    if (!ruleReply) systemPrompt += outOfHoursBlock(!!economy.flags.foraHorario);
    if (economy.flags.respostaRegra && !incomingWasAudio) {
      const lastMessage = history[history.length - 1];
      const lastAssistant = [...history].reverse().find((m: any) => m.role === "assistant");
      // Venda autônoma: a resposta pronta ("sim" virou link) nunca é engolida como "ok".
      const trivial =
        lastMessage?.role === "user" && !vendaAutonomaReply
          ? classifyTrivialMessage(lastMessage.content, lastAssistant?.content)
          : null;
      if (trivial === "ack") {
        await recordLlmUsage(supabase, economy, {
          ...usageBase,
          purpose: "reply",
          outcome: "rule_skip",
          economies: ["resposta_regra"],
        });
        logEvent("agent_reply_rule_skip", { conversation_id, kind: trivial });
        return new Response(JSON.stringify({ ok: true, skipped: true, reason: "rule_ack" }), {
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        });
      }
      if (trivial === "thanks" && !ruleReply) ruleReply = RULE_THANKS_REPLY;
    }

    let modelHistory: typeof history = history;
    let memorySummary: string | null = null;
    const recentCount = memoryRecentCount(economy.flags);
    if (recentCount !== null && !ruleReply && empresa_id) {
      const split = splitHistoryForMemory(history, recentCount);
      if (split.older.length > 0) {
        memorySummary = economy.memory?.summary ?? null;
        const pending = messagesAfterSummary(split.older, economy.memory);
        if (shouldRefreshSummary(economy.flags, economy.memory, pending)) {
          memorySummary =
            (await refreshConversationMemory(supabase, economy, {
              ...usageBase,
              empresaId: empresa_id,
              previousSummary: memorySummary,
              pending,
            })) ?? memorySummary;
        }
        // Sem resumo (falhou ou sem chave): segue com o histórico inteiro.
        if (memorySummary) {
          modelHistory = split.recent;
          economies.push("memoria_resumida");
        }
      }
    }

    const promptBeforeRedaction = systemPrompt;
    systemPrompt = redactCpfCandidatesForModel(systemPrompt);
    const modelConversation = (() => {
      const normalized = normalizeAgentConversationHistory(modelHistory);
      return redactCpfCandidatesInHistory(normalized);
    })();
    const safeMemorySummary = memorySummary ? redactCpfCandidatesForModel(memorySummary) : null;
    const promptCacheEnabled = !!economy.flags.promptCache;
    if (promptCacheEnabled) economies.push("prompt_cache");
    const messages = promptCacheEnabled
      ? cacheFriendlyMessages(
          redactCpfCandidatesForModel(stablePromptPrefix),
          redactCpfCandidatesForModel(promptBeforeRedaction.slice(stablePromptPrefix.length)),
          modelConversation,
          safeMemorySummary,
        )
      : [
          { role: "system", content: systemPrompt },
          ...(safeMemorySummary ? [memorySystemMessage(safeMemorySummary)] : []),
          ...modelConversation,
        ];
    // Segunda tentativa quando o modelo (de raciocínio) devolve vazio: sem o teto curto da economia.
    let uncappedRetry = false;
    const economyBody = async (body: any, provider: "openai" | "deepseek") => {
      const visibleTokens = uncappedRetry
        ? Math.max(agentMaxTokens(agentRuntime, null), DEFAULT_AGENT_MAX_TOKENS)
        : maxOutputTokens;
      // A folga de raciocínio vale só quando a economia de respostas curtas impõe o teto.
      body.max_tokens =
        provider === "openai" && (uncappedRetry || shortReplyTokens !== null)
          ? outputTokenBudget(String(body.model), visibleTokens)
          : visibleTokens;
      if (promptCacheEnabled && provider === "openai") {
        body.prompt_cache_key = await promptCacheKey(agent.id);
      }
      return body;
    };

    let aiResponse = "";
    let llmUsage: LlmUsageNumbers | null = null;
    let llmModelUsed: string | null = null;
    let llmStartedAt = Date.now();
    const llmSpan = telemetry ? await telemetry.span("llm.response.generate") : null;

    const generateReply = async () => {
      aiResponse = "";
      llmUsage = null;
      llmStartedAt = Date.now();
      if (ruleReply) {
        aiResponse = ruleReply;
        economies.push("resposta_regra");
      } else if (agent.llm_provider === "claude") {
        const platformKey = requirePlatformLlmKey();
        const body: any = await economyBody(
          {
            model: resolveAgentOpenAiModel(agentRuntime),
            messages: redactCpfCandidatesInHistory(messages),
            stream: false,
          },
          "openai",
        );
        llmModelUsed = body.model;
        const res = await fetchRedactedLlmPayload(
          withEconomyModelFallback(fetch),
          PLATFORM_LLM_ENDPOINT,
          {
            method: "POST",
            headers: {
              Authorization: `Bearer ${platformKey}`,
              "Content-Type": "application/json",
            },
          },
          body,
        );
        llmModelUsed = res.headers.get(ECONOMY_MODEL_HEADER) ?? body.model;
        if (!res.ok) {
          logEvent("platform_llm_request_failed", { conversation_id, status: res.status });
          if (res.status === 429) {
            throw new OpenAiRateLimitError((await readSafeOpenAiError(res)).code);
          }
          await res.body?.cancel();
          throw new Error(`Platform LLM error ${res.status}`);
        }
        const data = await res.json();
        llmUsage = extractUsage(data);
        const choice = data.choices?.[0]?.message;
        aiResponse = choice?.content || "";
      } else if (agent.llm_provider === "openai") {
        const openaiKey = llmApiKey || Deno.env.get("OPENAI_API_KEY");
        const body: any = await economyBody(
          {
            model: resolveAgentOpenAiModel(agentRuntime),
            messages: redactCpfCandidatesInHistory(messages),
          },
          "openai",
        );
        llmModelUsed = body.model;
        const res = await fetchRedactedLlmPayload(
          withEconomyModelFallback(fetch),
          "https://api.openai.com/v1/chat/completions",
          {
            method: "POST",
            headers: { Authorization: `Bearer ${openaiKey}`, "Content-Type": "application/json" },
          },
          body,
        );
        llmModelUsed = res.headers.get(ECONOMY_MODEL_HEADER) ?? body.model;
        if (!res.ok) {
          const providerError = await readSafeOpenAiError(res);
          logEvent("openai_request_failed", {
            status: res.status,
            provider_code: providerError.code,
            provider_type: providerError.type,
          });
          if (res.status === 429) throw new OpenAiRateLimitError(providerError.code);
          throw new Error(`OpenAI request failed (${res.status})`);
        }
        const data = await res.json();
        llmUsage = extractUsage(data);
        const choice = data.choices?.[0]?.message;
        aiResponse = choice?.content || "";
      } else if (agent.llm_provider === "deepseek") {
        const modelMap: Record<string, string> = {
          "deepseek-v3": "deepseek-chat",
          "deepseek-v2": "deepseek-chat",
        };
        const requestedModel = agent.llm_model || "deepseek-chat";
        const actualModel = modelMap[requestedModel] || requestedModel;
        logEvent("deepseek_request", { requested_model: requestedModel, model: actualModel });

        const body: any = await economyBody(
          { model: actualModel, messages: redactCpfCandidatesInHistory(messages) },
          "deepseek",
        );
        llmModelUsed = body.model;
        const res = await fetchRedactedLlmPayload(
          fetch,
          "https://api.deepseek.com/v1/chat/completions",
          {
            method: "POST",
            headers: {
              Authorization: `Bearer ${llmApiKey}`,
              "Content-Type": "application/json",
            },
          },
          body,
        );
        const resText = await res.text();
        logEvent("deepseek_response", { status: res.status });
        if (!res.ok) {
          throw new Error(`DeepSeek API error (${res.status})`);
        }
        const data = JSON.parse(resText);
        llmUsage = extractUsage(data);
        const choice = data.choices?.[0]?.message;
        aiResponse = choice?.content || "";
      }
    };
    const recordReplyUsage = async () => {
      if (!jobId) return;
      await recordLlmUsage(supabase, economy, {
        ...usageBase,
        purpose: "reply",
        outcome: ruleReply ? "rule_reply" : aiResponse ? "ok" : "empty",
        // "claude" é o legado que usa o LLM da plataforma (OpenAI).
        provider: ruleReply ? null : agent.llm_provider === "deepseek" ? "deepseek" : "openai",
        model: ruleReply ? null : llmModelUsed,
        ...(llmUsage ?? {}),
        latencyMs: ruleReply ? null : Date.now() - llmStartedAt,
        economies,
      });
    };
    // Limite de gasto (F14): integração pausada por estourar o limite = não chama o LLM e manda a
    // mensagem segura. Sem EVA_INTEGRATION_SPEND_GATE_ENABLED não consulta o banco.
    if (
      !ruleReply &&
      !(await integrationSpendAllowed(
        supabase,
        empresa_id,
        spendKeyForLlmProvider(agent.llm_provider),
      ))
    ) {
      await llmSpan?.end({ state: "error", errorCode: "spend_limit_paused" });
      logEvent("agent_llm_spend_limit_paused", {
        conversation_id,
        provider: agent.llm_provider ?? "unknown",
      });
      await sendAutomaticText(contact_number, EMPTY_LLM_REPLY_FALLBACK);
      // Passa para humano uma vez: com o agente pausado as próximas mensagens não chegam aqui.
      const { error: spendHandoffError } = await supabase
        .from("conversations")
        .update({ status: "transferred", agent_paused: true, paused_by: "ai" })
        .eq("id", conversation_id);
      if (spendHandoffError) {
        logEvent("agent_llm_spend_handoff_failed", {
          level: "error",
          conversation_id,
          error_code: spendHandoffError.code ?? "update_error",
        });
      }
      return new Response(JSON.stringify({ ok: true, fallback: "spend_limit_paused" }), {
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }
    await generateReply();
    if (!aiResponse && !ruleReply) {
      // Resposta vazia (raciocínio gastou o teto): registra e tenta UMA vez sem o teto curto.
      await recordReplyUsage();
      logEvent("agent_llm_empty_response_retry", {
        conversation_id,
        provider: agent.llm_provider ?? "unknown",
      });
      uncappedRetry = true;
      economies.push("retry_sem_teto");
      await generateReply();
    }
    await recordReplyUsage();

    if (!aiResponse) {
      await llmSpan?.end({ state: "error", errorCode: "empty_response" });
      logEvent("agent_llm_empty_response", {
        conversation_id,
        provider: agent.llm_provider ?? "unknown",
      });
      fail("process_message_llm_failed", "empty_response", {
        status: 200,
        context: { provider: agent.llm_provider ?? "unknown", fallback: "safe_message" },
      });
      // Nunca silêncio nem 500: a pessoa recebe uma mensagem segura.
      await sendAutomaticText(contact_number, EMPTY_LLM_REPLY_FALLBACK);
      return new Response(JSON.stringify({ ok: true, fallback: "empty_ai_response" }), {
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }
    await llmSpan?.end({ state: "ok", attributes: { provider: agent.llm_provider ?? "unknown" } });

    // --- CLINIC MARKERS: capture SET_LEAD_FIELD, handle SEND_REGISTRATION_LINK + CREATE_CLINIC_ACCOUNT ---
    // 1) Capture SET_LEAD_FIELD:field=value lines and strip them from the response.
    aiResponse = redirectLegacyClinicAction(aiResponse);
    if (receptiveTurn?.forcedMarker) {
      // SEND_MAGIC_LINK só é tratado com job (chave idempotente); sem job o
      // marcador não é forçado.
      const forced =
        receptiveTurn.forcedMarker === "SEND_MAGIC_LINK" && !jobId
          ? null
          : receptiveTurn.forcedMarker;
      aiResponse = applyForcedMarker(aiResponse, forced);
    }
    if (
      magicLinkEnabled &&
      historyContainsCpf &&
      /^[ \t]*SEND_MAGIC_LINK[ \t]*$/im.test(aiResponse)
    ) {
      whatsappVideoCpfConfirmationTurn = true;
    }
    // This happens after the legacy redirect on purpose: mixing a legacy
    // provider marker with the new handoff fails closed into the legacy safe
    // response instead of creating an authenticated-portal handoff.
    const patientRegistrationHandoff = parseWhatsAppPatientRegistrationHandoff(aiResponse);
    aiResponse = patientRegistrationHandoff.responseWithoutMarker;
    // OPEN_PLAN_CHECKOUT:plan=<código> nunca chega ao cliente, com ou sem a flag.
    const planCheckoutMarker = parsePlanCheckoutMarker(aiResponse);
    aiResponse = planCheckoutMarker.responseWithoutMarker;
    const clinicEnabled = LEGACY_CLINIC_PROVIDER_EFFECTS && !!clinicCfg?.enabled;
    const keepOpenAfterAccount = !!clinicCfg?.keep_open_after_account;
    const setFieldRegex =
      /^[ \t]*SET_LEAD_FIELD:(name|cpf|email|birth_date|vidas|tipo_cliente)=(.+)$/gim;
    const capturedFields: Record<string, string> = {};
    let mAnyField: RegExpExecArray | null;
    while ((mAnyField = setFieldRegex.exec(aiResponse)) !== null) {
      const field = mAnyField[1].toLowerCase();
      let value = (mAnyField[2] || "").trim();
      if (!value) continue;
      if (field === "cpf") value = value.replace(/\D/g, "");
      capturedFields[field] = value;
    }
    // Always strip these lines from visible text, even if not enabled (defensive).
    aiResponse = aiResponse.replace(setFieldRegex, "").replace(/\n{3,}/g, "\n\n");
    // Tipo de cliente e vidas lidos pelo roteador do receptivo vão para o lead
    // (o que o modelo marcou com SET_LEAD_FIELD prevalece).
    for (const [field, value] of Object.entries(receptiveTurn?.leadFields ?? {})) {
      if (value && !capturedFields[field]) capturedFields[field] = value;
    }

    // 1b) Hybrid capture — regex over last user turn + LLM fallback using the agent's own LLM.
    if (clinicEnabled) {
      try {
        const { runHybridCapture } = await import("../_shared/leadExtractor.ts");
        const { extractWithAgentLLM } = await import("../_shared/leadLlmExtractor.ts");
        const reqFields: string[] = (
          Array.isArray(clinicCfg?.required_fields) && clinicCfg.required_fields.length > 0
            ? clinicCfg.required_fields
            : ["name", "cpf"]
        ) as string[];
        const safeReqFields = whatsappVideoCpfConfirmationTurn
          ? reqFields.filter((field) => field.toLowerCase() !== "cpf")
          : reqFields;
        const convHistory = [
          ...redactCpfCandidatesInHistory(history as any[]).map((m: any) => ({
            role: m.role,
            content: m.content,
          })),
          { role: "assistant", content: aiResponse },
        ];
        const { data: convRow0 } = await supabase
          .from("conversations")
          .select("lead_data")
          .eq("id", conversation_id)
          .single();
        const currentLD = { ...((convRow0?.lead_data as any) || {}), ...capturedFields };
        if (whatsappVideoCpfConfirmationTurn) delete currentLD.cpf;
        const hybrid = runHybridCapture(convHistory, safeReqFields, currentLD);
        for (const [f, v] of Object.entries(hybrid.captured)) {
          if (v && !capturedFields[f]) capturedFields[f] = v;
        }
        const merged1 = { ...currentLD, ...capturedFields };
        const stillMissing = safeReqFields.filter((f) => !merged1[f]);
        if (stillMissing.length > 0 && hybrid.needsLLMFallback) {
          const extra = await extractWithAgentLLM({
            history: convHistory as any,
            required_fields: safeReqFields,
            current_data: merged1,
            llm_provider: agent.llm_provider,
            llm_model: agent.llm_model,
            llm_api_key: llmApiKey,
          });
          for (const [f, v] of Object.entries(extra)) {
            if (v && !capturedFields[f]) capturedFields[f] = v;
          }
        }
      } catch (e) {
        logEvent("hybrid_capture_failed", {
          conversation_id,
          error_type: e instanceof Error ? e.name : "unknown",
        });
      }
    }

    if (Object.keys(capturedFields).length > 0) {
      // CPF confirmation for a WhatsApp video-session request is transient
      // authorization input, never lead data.
      if (whatsappVideoCpfConfirmationTurn) delete capturedFields.cpf;
      const { data: convRow } = await supabase
        .from("conversations")
        .select("lead_data")
        .eq("id", conversation_id)
        .single();
      const mergedLeadData = { ...((convRow?.lead_data as any) || {}), ...capturedFields };
      await supabase
        .from("conversations")
        .update({ lead_data: mergedLeadData })
        .eq("id", conversation_id);
      console.log(
        `Clinic: captured fields ${Object.keys(capturedFields).join(",")} for conversation ${conversation_id}`,
      );
    }

    // O marcador do autocadastro MobiPedidos nunca chega ao cliente, com ou sem flag.
    const mobipedidosSignup = parseWhatsAppSignupMarker(aiResponse);
    aiResponse = mobipedidosSignup.responseWithoutMarker;
    let shouldTransfer = aiResponse.includes("TRANSFER_LEAD");
    let salesRouteReason: string | null = null;
    if ((edenV2Enabled || vendaAutonomaOn) && !shouldTransfer) {
      // Éden v2: who sells is decided here, not by the model (5+ vidas = humano).
      const { data: routingRow } = await supabase
        .from("conversations")
        .select("lead_data")
        .eq("id", conversation_id)
        .single();
      const route = decideSalesRoute({
        ...((routingRow?.lead_data as Record<string, unknown>) || {}),
        ...capturedFields,
      });
      if (route.transfer) {
        shouldTransfer = true;
        salesRouteReason = route.reason;
        logEvent("eden_v2_sales_route_transfer", { conversation_id, reason: route.reason });
      }
    }
    const shouldEndConversation = aiResponse.includes("END_CONVERSATION");
    let cleanResponse = aiResponse
      .replace(/TRANSFER_LEAD/g, "")
      .replace(/END_CONVERSATION/g, "")
      .trim();

    // Autocadastro MobiPedidos: nome, CNPJ e e-mail vieram no marcador. Nenhum link vai ao chat: a
    // pessoa recebe no e-mail o convite para confirmar e criar a senha, e a loja nasce quando ela
    // entrar. O marcador pode ser ditado pelo cliente (injeção de prompt), por isso valem os mesmos
    // limites do site: telefone, CNPJ e e-mail. Resposta fixa, sem a prosa da IA.
    if (
      mobipedidosSignup.requested &&
      mobipedidosSignupEnabled &&
      !shouldTransfer &&
      contact_number
    ) {
      try {
        const phone = canonicalPhone(contact_number);
        const signupRpc = (fn: string, args: Record<string, unknown>) => supabase.rpc(fn, args);
        if (!mobipedidosSignup.data) {
          cleanResponse = whatsappSignupReply("INVALID");
        } else if (
          !(await consumeSignupLimits(
            { rpc: signupRpc, sha256Hex },
            signupRateKeys({
              origin: { scope: "wa", value: phone },
              phone,
              cnpj: mobipedidosSignup.data.cnpj,
              email: mobipedidosSignup.data.email,
            }),
          ))
        ) {
          cleanResponse = whatsappSignupReply({ status: "RATE_LIMITED" });
        } else {
          // A conversa já prova o número: aqui não há código (codeDigest e sendCode ficam fechados).
          const outcome = await runWhatsAppSignup(
            {
              rpc: signupRpc,
              sha256Hex,
              ...createSelfSignupAuth(supabase.auth.admin as never),
              codeDigest: () => Promise.resolve(null),
              sendCode: () => Promise.resolve(false),
              log: logEvent,
            },
            {
              channel: "WHATSAPP",
              ...mobipedidosSignup.data,
              ownerName:
                contact_name && contact_name.trim().length >= 2
                  ? contact_name.trim().slice(0, 120)
                  : null,
              legalName: null,
              phone,
              empresaId: empresa_id,
              conversationId: conversation_id,
              consent: {
                type: "WHATSAPP_REQUEST",
                status: "GRANTED",
                grantedAt: new Date().toISOString(),
                channel: "MOBIPEDIDOS_WHATSAPP",
                conversationId: conversation_id,
              },
            },
          );
          cleanResponse = whatsappSignupReply(outcome);
        }
      } catch {
        logEvent("mobipedidos_signup_failed", { conversation_id, code: "unavailable" });
        cleanResponse = whatsappSignupReply({ status: "FAILED" });
      }
    }

    // Link assinado do portal (cadastro, primeira consulta grátis e contratação).
    // Devolve null quando o primeiro acesso não pode ser emitido agora.
    const issuePortalLink = async (): Promise<string | null> => {
      const signingSecret = Deno.env.get("EVA_PATIENT_FIRST_ACCESS_CHALLENGE_SECRET")?.trim();
      if (!(jobId && incomingMessageId && device_id && signingSecret)) {
        logEvent("whatsapp_patient_registration_handoff_requested", {
          conversation_id,
          job_id: jobId,
          external_effects: false,
        });
        return null;
      }
      const { data: issued, error: issueError } = await supabase.rpc(
        "eva_patient_first_access_whatsapp_issue",
        {
          p_conversation_id: conversation_id,
          p_inbound_message_id: incomingMessageId,
          p_agent_id: agent.id,
          p_device_id: device_id,
        },
      );
      const challengeId =
        issued && typeof issued === "object" && typeof issued.challengeId === "string"
          ? issued.challengeId
          : null;
      const outcome =
        issued && typeof issued === "object" && typeof issued.outcome === "string"
          ? issued.outcome
          : "UNAVAILABLE";
      if (!issueError && outcome === "ISSUED" && challengeId) {
        const challenge = await signPatientFirstAccessChallenge(challengeId, signingSecret);
        logEvent("whatsapp_patient_first_access_issued", {
          conversation_id,
          job_id: jobId,
          challenge_outcome: outcome,
          external_effects: false,
        });
        return `${configuredPatientOrigin()}/entrada-clinica?challenge=${encodeURIComponent(challenge)}`;
      }
      logEvent("whatsapp_patient_first_access_unavailable", {
        conversation_id,
        job_id: jobId,
        issue_error: Boolean(issueError),
        challenge_outcome: outcome,
        external_effects: false,
      });
      return null;
    };
    // O link fica sozinho na linha: pontuação colada no fim quebra o link no WhatsApp.
    const PORTAL_LINK_FOOTER =
      "O link é pessoal e expira em 20 minutos. Não envie CPF, senha ou dados de pagamento pelo WhatsApp.";

    // Flag eva.proposta_profissional (DESLIGADA): a Eva fechou a venda (fora do cadastro pelo chat)
    // e já tem plano e CPF. A mesma RPC da vendedora (eva_sales_proposal_send) grava a proposta e
    // devolve o link /proposta/:token com o resumo. Flag desligada, falta de dado ou qualquer falha
    // = null, e segue o link do portal de hoje logo abaixo.
    let proposalReply: string | null = null;
    if (patientRegistrationHandoff.requested && !shouldTransfer && !whatsappChat && empresa_id) {
      try {
        const { data: proposalLead } = await supabase
          .from("conversations")
          .select("lead_data")
          .eq("id", conversation_id)
          .maybeSingle();
        proposalReply = await evaProposalReply(
          (fn, args) => supabase.rpc(fn, args),
          {
            empresaId: empresa_id,
            conversationId: conversation_id,
            leadData: {
              ...((proposalLead?.lead_data as Record<string, unknown>) || {}),
              ...(receptiveTurn?.leadFields ?? {}),
            },
            origin: configuredPatientOrigin(),
          },
          logEvent,
        );
      } catch {
        proposalReply = null;
      }
    }
    // PIX de plano de tabela pelo chat (flag eva.venda_pix_chat): abre ou continua o cadastro
    // guiado com o plano escolhido. Plano fora da tabela é recusado e cai no menu de planos.
    // Flag desligada ou cadastro pelo chat desligado: o marcador já saiu do texto e nada acontece.
    let planCheckoutReply: string | null = null;
    if (
      !proposalReply &&
      planCheckoutMarker.requested &&
      vendaPixChat &&
      whatsappChat &&
      !shouldTransfer
    ) {
      if (!planCheckoutMarker.planCode)
        logEvent("whatsapp_chat_plan_checkout_refused", { conversation_id, reason: "plan_code" });
      planCheckoutReply = planCheckoutMarker.planCode
        ? await startWhatsAppChatPlanCheckout(
            whatsappChat,
            conversation_id,
            planCheckoutMarker.planCode,
          )
        : await startWhatsAppChatRegistration(whatsappChat, conversation_id);
    }
    if (proposalReply) {
      cleanResponse = proposalReply;
    } else if (planCheckoutReply) {
      // Como no cadastro: a prosa da IA sai, para não prometer PIX ou ativação antes do passo fixo.
      cleanResponse = planCheckoutReply;
      whatsappChatReminder = null;
    } else if (patientRegistrationHandoff.requested && !shouldTransfer) {
      // The marker means only that the customer asked to continue. Discard the
      // LLM prose so wording such as "cadastro concluído" or "processando"
      // cannot precede the deterministic first-access boundary.
      // With eva.whatsapp_cadastro_chat on, the registration happens right here in the chat.
      const chatStart = whatsappChat
        ? await startWhatsAppChatRegistration(whatsappChat, conversation_id)
        : null;
      // Flag eva.portal_handoff_whatsapp (DESLIGADA): o link abre o cadastro já com nome e
      // celular (passagem de uso único do #996). Flag desligada ou falha: o link de hoje.
      const handoffLink = chatStart
        ? null
        : await issueWhatsAppPortalHandoffLink(
            {
              rpc: (fn, args) => supabase.rpc(fn, args),
              findLead: async (empresaId, conversationId) => {
                const { data, error } = await supabase
                  .from("crm_leads")
                  .select("id, contact_name")
                  .eq("conversation_id", conversationId)
                  .eq("empresa_id", empresaId)
                  .maybeSingle();
                return error || !data ? null : data;
              },
              log: logEvent,
            },
            {
              empresaId: empresa_id,
              conversationId: conversation_id,
              canonicalPhone: contact_number ? canonicalPhone(contact_number) : null,
              conversationName: contact_name,
              origin: configuredPatientOrigin(),
            },
          );
      const portalLink = chatStart ? null : (handoffLink ?? (await issuePortalLink()));
      const vendaLinkLead = portalLinkLead(vendaAutonomaCtx);
      cleanResponse = chatStart
        ? chatStart
        : !portalLink
          ? whatsappPatientRegistrationHandoffCopy()
          : vendaLinkLead
            ? `${vendaLinkLead}\n${portalLink}\n${PORTAL_LINK_FOOTER}`
            : `Pelo link abaixo você faz seu cadastro e a primeira consulta grátis, e depois pode escolher seu plano:\n${portalLink}\n${PORTAL_LINK_FOOTER}`;
      if (chatStart) whatsappChatReminder = null;
    }

    // Consulta pelo WhatsApp (flag eva.whatsapp_cadastro_chat, desligada: o RPC devolve DESLIGADO
    // e nada muda). A cobertura vem do banco, a resposta é fixa e o link sai pelo mesmo comando
    // de vídeo do portal logo abaixo; reenvio devolve o link da sessão já aberta.
    const consultaIntent = !shouldTransfer ? detectConsultaIntent(incomingMessageContent) : null;
    if (consultaIntent && magicLinkEnabled && jobId) {
      const consulta = await resolveConsultaReply(supabase, conversation_id, consultaIntent);
      if (consulta) {
        cleanResponse = consulta.forceVideoLink
          ? `${consulta.text}
SEND_MAGIC_LINK`
          : consulta.text;
        logEvent("whatsapp_consulta_routed", { conversation_id, decision: consulta.decision });
      }
    }
    // This marker is intentionally handled outside the legacy clinic flow.
    // It is a server-side command keyed by the inbound job, never a CPF or
    // provider URL supplied by a browser/LLM.  A retry of the same job only
    // returns the recorded receipt and cannot create a second consultation.
    if (magicLinkEnabled && /^[ \t]*SEND_MAGIC_LINK[ \t]*$/im.test(cleanResponse) && jobId) {
      cleanResponse = cleanResponse.replace(/^[ \t]*SEND_MAGIC_LINK[ \t]*$/gim, "").trim();
      let medicalToken: string | null = null;
      try {
        medicalToken = mobmedical.getMedicalApiToken();
      } catch {
        medicalToken = null;
      }
      const video = await issueWhatsAppVideoSession({
        service: supabase,
        conversationId: conversation_id,
        idempotencyKey: jobId,
        cpfConfirmation: extractCpfConfirmationFromInboundMessage(
          incomingSealedCpf ?? incomingMessageContent,
        ),
        medicalToken,
        holderPhone: true,
      });
      if (video.status === "ACTIVE") {
        cleanResponse =
          `${cleanResponse}\n\nAcesse sua videochamada por este link individual:\n${video.sessionUrl}`.trim();
        logEvent("clinic_whatsapp_video_session_sent", {
          conversation_id,
          reused: video.reused,
          external_effects: video.externalEffects,
        });
      } else if (video.status === "NEED_CPF") {
        cleanResponse = PRONTO_CPF_REQUEST_COPY;
      } else {
        logEvent("clinic_whatsapp_video_session_unavailable", {
          conversation_id,
          outcome: video.status,
        });
        // DENIED cobre quem ainda não é paciente (ou CPF que não confere): em
        // vez de encerrar, a pessoa recebe o link do portal, onde entra ou se
        // cadastra e faz a primeira consulta grátis. A resposta não diz se o
        // CPF existe.
        // Conta confere mas sem plano/direito ativo: diz o motivo e manda o link de ENTRAR
        // (não o de cadastro), onde a pessoa vê o plano ou usa a consulta grátis.
        const noCoverage = video.status === "DENIED" && video.reason === "NO_COVERAGE";
        const portalLink =
          video.status === "DENIED" && clinicCfg?.enabled && !noCoverage
            ? await issuePortalLink()
            : null;
        cleanResponse = noCoverage
          ? `Encontrei o seu cadastro, mas não há um plano ativo ou consulta grátis disponível para liberar a videochamada agora. Entre no portal para ver seu plano ou contratar:
${configuredPatientOrigin()}/login
Não envie CPF, senha ou dados de pagamento pelo WhatsApp.`
          : portalLink
            ? `Não consegui liberar a videochamada por aqui. Pelo link abaixo você entra no portal, ou faz seu cadastro com a primeira consulta grátis, e inicia o atendimento:\n${portalLink}\n${PORTAL_LINK_FOOTER}`
            : "Não foi possível confirmar os dados para liberar o pronto atendimento com segurança. Entre pelo portal oficial do paciente ou fale com o suporte da clínica. Não informe seus dados novamente por este canal.";
      }
    }
    // Marcador que nenhum fluxo tratou nunca chega ao cliente.
    cleanResponse = cleanResponse.replace(/^[ \t]*SEND_MAGIC_LINK[ \t]*$/gim, "").trim();

    // 2) SEND_REGISTRATION_LINK (Option B) — substitute by real link from clinic config.
    if (clinicEnabled && /SEND_REGISTRATION_LINK/.test(cleanResponse)) {
      const link = (clinicCfg?.registration_link || "").trim();
      cleanResponse = cleanResponse.replace(/SEND_REGISTRATION_LINK/g, link).trim();
    } else {
      cleanResponse = cleanResponse.replace(/SEND_REGISTRATION_LINK/g, "").trim();
    }

    // 3) CREATE_CLINIC_ACCOUNT (Option A) — strip token, then call API if data complete.
    const requestedClinicAccount =
      clinicEnabled && /CREATE_CLINIC_ACCOUNT/.test(cleanResponse) && !shouldTransfer;
    cleanResponse = cleanResponse.replace(/CREATE_CLINIC_ACCOUNT/g, "").trim();

    const shouldCreateClinicAccount = requestedClinicAccount;

    if (shouldCreateClinicAccount) {
      try {
        const { data: convForClinic } = await supabase
          .from("conversations")
          .select("lead_data, clinic_account_created")
          .eq("id", conversation_id)
          .single();

        if (convForClinic?.clinic_account_created) {
          console.log("Clinic: account already created — skipping");
        } else {
          const ld = (convForClinic?.lead_data as any) || {};
          const requiredFields: string[] = (
            Array.isArray(clinicCfg?.required_fields) && clinicCfg.required_fields.length > 0
              ? clinicCfg.required_fields
              : ["name", "cpf"]
          ) as string[];

          // Validate each required field per format
          const invalid: string[] = [];
          const missing: string[] = [];
          const normalized: Record<string, string> = {};

          for (const f of requiredFields) {
            const raw = (ld[f] ?? "").toString().trim();
            if (!raw) {
              missing.push(f);
              continue;
            }
            if (f === "cpf") {
              const digits = raw.replace(/\D/g, "");
              if (digits.length !== 11) {
                invalid.push("cpf");
                continue;
              }
              normalized.cpf = digits;
            } else if (f === "name") {
              if (raw.split(/\s+/).filter(Boolean).length < 2) {
                invalid.push("name");
                continue;
              }
              normalized.name = raw;
            } else if (f === "email") {
              if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(raw)) {
                invalid.push("email");
                continue;
              }
              normalized.email = raw;
            } else if (f === "birth_date") {
              if (!/^\d{4}-\d{2}-\d{2}$/.test(raw)) {
                invalid.push("birth_date");
                continue;
              }
              normalized.birth_date = raw;
            } else {
              normalized[f] = raw;
            }
          }

          if (missing.length > 0 || invalid.length > 0) {
            const problems = [
              missing.length ? `faltando: ${missing.join(", ")}` : "",
              invalid.length ? `inválido: ${invalid.join(", ")}` : "",
            ]
              .filter(Boolean)
              .join(" | ");
            const reprompt = `[SYSTEM: Não foi possível criar a conta na clínica — ${problems}. Peça ao lead o(s) dado(s) faltante(s)/corretos, UM POR VEZ, sem mencionar erro técnico. NÃO emita CREATE_CLINIC_ACCOUNT novamente até coletar tudo.]`;
            await supabase.from("messages").insert({
              conversation_id,
              role: "system",
              content: reprompt,
            });
            console.log(
              `Clinic: reprompt injected (${problems}) for conversation ${conversation_id}`,
            );
          } else {
            const medicalBase = String(clinicApiOverride?.base || "").trim();
            const medicalToken = String(clinicApiOverride?.token || "").trim();
            if (!medicalBase || !medicalToken) {
              console.log("Clinic: shared provider credential unavailable — skipping API call");
            } else {
              const body: Record<string, string> = {
                ...normalized,
                phone: normalizePhone(contact_number),
              };

              // The legacy raw-response path must enforce the same server-owned
              // destination boundary as every shared clinic adapter.
              const validatedMedical = mobmedical.getMedicalConfig(medicalBase, medicalToken);
              const apiUrl = `${validatedMedical.base}/api/clinic/create-patient/`;
              logEvent("clinic_create_patient_request", {
                conversation_id,
                field_count: Object.keys(body).length,
              });
              const res = await fetch(apiUrl, {
                method: "POST",
                redirect: "error",
                headers: {
                  Authorization: `Bearer ${validatedMedical.token}`,
                  "Content-Type": "application/json",
                },
                body: JSON.stringify(body),
                signal: AbortSignal.timeout(15_000),
              });

              await res.text();
              if (res.ok) {
                await supabase
                  .from("conversations")
                  .update({
                    clinic_account_created: true,
                    clinic_account_created_at: new Date().toISOString(),
                    clinic_account_created_at_source: "event",
                  })
                  .eq("id", conversation_id);
                console.log(
                  `Clinic: account created for conversation ${conversation_id} (status ${res.status})`,
                );

                const portalUrl =
                  String((clinicCfg as any)?.portal_url || "").trim() ||
                  "https://portal.mobimedical.com.br/";
                let accessLink = "";
                try {
                  const access = await mobmedical.loginPatient(
                    { cpf: normalized.cpf },
                    clinicApiOverride,
                  );
                  if (/^https:\/\//i.test(String(access?.magic_link || ""))) {
                    accessLink = String(access.magic_link);
                  }
                } catch (error) {
                  logEvent("clinic_access_link_failed", {
                    conversation_id,
                    error_type: error instanceof Error ? error.name : "unknown",
                  });
                }
                const credentialsMsg = accessLink
                  ? `Seu cadastro foi criado com sucesso. Use este link temporário para acessar: ${accessLink}`
                  : `Seu cadastro foi criado com sucesso. Acesse o portal oficial e solicite seu link temporário: ${portalUrl}`;

                // Send LLM's confirmation text first (if any), then credentials, then pause.
                try {
                  if (cleanResponse && cleanResponse.trim()) {
                    await sendAutomaticText(contact_number, cleanResponse);
                  }
                } catch (e) {
                  logEvent("clinic_pre_credentials_send_failed", {
                    conversation_id,
                    error_type: e instanceof Error ? e.name : "unknown",
                  });
                }

                try {
                  await sendAutomaticText(contact_number, credentialsMsg, {
                    source: "clinic_activation",
                    auditContent: "[Link temporário de acesso à clínica enviado]",
                  });
                } catch (e) {
                  logEvent("clinic_credentials_send_failed", {
                    conversation_id,
                    error_type: e instanceof Error ? e.name : "unknown",
                  });
                }

                if (keepOpenAfterAccount) {
                  await supabase
                    .from("conversations")
                    .update({ is_waiting_reply: false })
                    .eq("id", conversation_id);
                  await supabase.from("messages").insert({
                    conversation_id,
                    role: "system",
                    content:
                      "[SYSTEM: A conta do lead foi criada com sucesso e as credenciais já foram enviadas. A partir de agora, assuma um tom RECEPTIVO: permaneça disponível para tirar dúvidas sobre acesso ao portal, login, uso da clínica e próximos passos. NÃO reinicie a prospecção, NÃO repita a oferta e NÃO encerre a conversa. Responda de forma prestativa ao que o lead perguntar.]",
                  });
                  console.log(
                    `Clinic: conversation ${conversation_id} kept open after account creation (keep_open_after_account=true)`,
                  );
                  return new Response(
                    JSON.stringify({
                      ok: true,
                      clinic_account_created: true,
                      paused: false,
                      kept_open: true,
                    }),
                    {
                      headers: { ...corsHeaders, "Content-Type": "application/json" },
                    },
                  );
                } else {
                  await supabase
                    .from("conversations")
                    .update({
                      agent_paused: true,
                      paused_by: "ai",
                      is_waiting_reply: false,
                      status: "closed",
                    })
                    .eq("id", conversation_id);
                  console.log(
                    `Clinic: conversation ${conversation_id} paused after account creation`,
                  );

                  return new Response(
                    JSON.stringify({ ok: true, clinic_account_created: true, paused: true }),
                    {
                      headers: { ...corsHeaders, "Content-Type": "application/json" },
                    },
                  );
                }
              } else {
                logEvent("clinic_create_patient_failed", {
                  conversation_id,
                  status: res.status,
                  error_type: "upstream_error",
                });
                const reprompt = `[SYSTEM: A API da clínica retornou erro ${res.status} ao criar a conta. Informe ao lead com naturalidade que houve um problema no cadastro e pergunte se ele prefere tentar de novo confirmando os dados, ou receber o link para cadastro pelo site (SEND_REGISTRATION_LINK). NÃO emita CREATE_CLINIC_ACCOUNT de novo sem antes revalidar com o lead.]`;
                await supabase.from("messages").insert({
                  conversation_id,
                  role: "system",
                  content: reprompt,
                });
              }
            }
          }
        }
      } catch (clinicErr) {
        logEvent("clinic_create_patient_failed", {
          conversation_id,
          error_type: clinicErr instanceof Error ? clinicErr.name : "unknown",
        });
      }
    }

    // --- FREE TRIAL ACCOUNT (CREATE_TEST_ACCOUNT) ---
    // Cria tag configurável + paciente (com plan_expiry_date opcional) e envia credenciais.
    // Diferente do CREATE_CLINIC_ACCOUNT, NÃO pausa a conversa — o agente continua disponível.
    const freeTrialEnabled = !!clinicCfg?.free_trial_enabled;
    const requestedTestAccount =
      clinicEnabled &&
      freeTrialEnabled &&
      /CREATE_TEST_ACCOUNT/.test(cleanResponse) &&
      !shouldTransfer;
    cleanResponse = cleanResponse.replace(/CREATE_TEST_ACCOUNT/g, "").trim();

    const wantsTestAccount = requestedTestAccount;

    if (wantsTestAccount) {
      try {
        const { data: convForTrial } = await supabase
          .from("conversations")
          .select("lead_data, clinic_account_created")
          .eq("id", conversation_id)
          .single();

        if (convForTrial?.clinic_account_created) {
          console.log("Free trial: account already created — skipping");
        } else {
          const ld = (convForTrial?.lead_data as any) || {};
          const cpf = String(ld?.cpf || "").replace(/\D/g, "");
          const name = (ld?.name && String(ld.name).trim()) || cleanContactName || "";

          // valida cpf (11) e name (2+ palavras)
          const nameOk = name.split(/\s+/).filter(Boolean).length >= 2;
          if (cpf.length !== 11 || !nameOk) {
            const missing = [
              cpf.length !== 11 ? "CPF (11 dígitos)" : "",
              !nameOk ? "nome completo" : "",
            ]
              .filter(Boolean)
              .join(" e ");
            const reprompt = `[SYSTEM: Para ativar o teste grátis, ainda falta ${missing}. Peça ao lead, sem mencionar erro técnico, e só então emita CREATE_TEST_ACCOUNT novamente.]`;
            await supabase
              .from("messages")
              .insert({ conversation_id, role: "system", content: reprompt });
            console.log(`Free trial: reprompt (${missing}) conv ${conversation_id}`);
          } else {
            const tagName = String(clinicCfg?.free_trial_tag_name || "Usuário teste 7 dias");
            const days = Number(clinicCfg?.free_trial_days ?? 7);
            const setExpiry = clinicCfg?.free_trial_set_expiry !== false;

            // data São Paulo + days
            let expiry: string | undefined;
            if (setExpiry) {
              const spNow = new Date(
                new Date().toLocaleString("en-US", { timeZone: "America/Sao_Paulo" }),
              );
              spNow.setDate(spNow.getDate() + (Number.isFinite(days) ? days : 0));
              const y = spNow.getFullYear();
              const mo = String(spNow.getMonth() + 1).padStart(2, "0");
              const d = String(spNow.getDate()).padStart(2, "0");
              expiry = `${y}-${mo}-${d}`;
            }

            try {
              // 1) tag idempotente
              let tagId: number | string | undefined;
              try {
                const tag: any = await mobmedical.createTag({ name: tagName }, clinicApiOverride);
                tagId = tag?.id ?? tag?.tag_id;
              } catch (tagErr) {
                // Provider messages can echo patient data: log the code only.
                fail("free_trial_create_tag_failed", failureReason(tagErr, "create_tag_failed"));
              }

              // 2) cria paciente com tag + expiry
              const patientInput: any = {
                name,
                cpf,
                phone: normalizePhone(contact_number),
              };
              if (ld?.email) patientInput.email = ld.email;
              if (ld?.birth_date) patientInput.birth_date = ld.birth_date;
              if (tagId !== undefined && tagId !== null) patientInput.tags = [tagId];
              if (expiry) patientInput.plan_expiry_date = expiry;

              let created = false;
              let createdNew = false;
              try {
                await mobmedical.createPatient(patientInput, clinicApiOverride);
                created = true;
                createdNew = true;
              } catch (cpErr: any) {
                const status = cpErr?.status;
                const hay = `${cpErr?.raw || ""} ${cpErr?.message || ""}`.toLowerCase();
                const isDup =
                  status === 400 ||
                  status === 409 ||
                  /existe|já|cadastrad|duplicad|already/.test(hay);
                if (isDup) {
                  // já existe: tenta atualizar para aplicar tag/expiry
                  try {
                    const upd: any = { cpf };
                    if (tagId !== undefined && tagId !== null) upd.tags = [tagId];
                    if (expiry) upd.plan_expiry_date = expiry;
                    await mobmedical.updatePatient(upd, clinicApiOverride);
                  } catch (updErr) {
                    fail(
                      "free_trial_update_patient_failed",
                      failureReason(updErr, "update_patient_failed"),
                    );
                  }
                  created = true;
                } else {
                  throw cpErr;
                }
              }

              if (created) {
                await supabase
                  .from("conversations")
                  .update({
                    clinic_account_created: true,
                    clinic_account_created_at: new Date().toISOString(),
                    clinic_account_created_at_source: "event",
                  })
                  .eq("id", conversation_id);

                const portalUrl =
                  String((clinicCfg as any)?.portal_url || "").trim() ||
                  "https://portal.mobimedical.com.br/";
                let accessLink = "";
                if (createdNew) {
                  try {
                    const access = await mobmedical.loginPatient({ cpf }, clinicApiOverride);
                    if (/^https:\/\//i.test(String(access?.magic_link || ""))) {
                      accessLink = String(access.magic_link);
                    }
                  } catch (error) {
                    logEvent("free_trial_access_link_failed", {
                      conversation_id,
                      error_type: error instanceof Error ? error.name : "unknown",
                    });
                  }
                }
                const credentialsMsg = accessLink
                  ? `Seu teste gratuito de ${days} dias foi ativado. Use este link temporário para acessar: ${accessLink}`
                  : `Seu teste gratuito de ${days} dias foi ativado. Acesse o portal oficial e solicite seu link temporário: ${portalUrl}`;

                // envia texto do LLM (se houver) + credenciais, SEM pausar a conversa
                try {
                  if (cleanResponse && cleanResponse.trim()) {
                    await sendAutomaticText(contact_number, cleanResponse);
                  }
                } catch (e) {
                  logEvent("free_trial_pre_credentials_send_failed", {
                    conversation_id,
                    error_type: e instanceof Error ? e.name : "unknown",
                  });
                }
                try {
                  await sendAutomaticText(contact_number, credentialsMsg, {
                    source: "clinic_activation",
                    auditContent: "[Link temporário de acesso à clínica enviado]",
                  });
                } catch (e) {
                  logEvent("free_trial_credentials_send_failed", {
                    conversation_id,
                    error_type: e instanceof Error ? e.name : "unknown",
                  });
                }

                console.log(
                  `Free trial: conta criada conv ${conversation_id} (tag=${tagName}, expiry=${expiry ?? "n/d"}) — conversa segue ativa`,
                );
                return new Response(
                  JSON.stringify({ ok: true, free_trial_created: true, paused: false }),
                  {
                    headers: { ...corsHeaders, "Content-Type": "application/json" },
                  },
                );
              }
            } catch (apiErr: any) {
              logEvent("free_trial_api_failed", {
                conversation_id,
                status: apiErr?.status ?? null,
                error_type: apiErr instanceof Error ? apiErr.name : "unknown",
              });
              const reprompt = `[SYSTEM: Não foi possível ativar o teste grátis agora (erro ${apiErr?.status ?? "?"}). Informe ao lead com naturalidade e ofereça tentar novamente em instantes ou falar com um atendente. NÃO emita CREATE_TEST_ACCOUNT de novo sem revalidar.]`;
              await supabase
                .from("messages")
                .insert({ conversation_id, role: "system", content: reprompt });
            }
          }
        }
      } catch (trialErr) {
        logEvent("free_trial_handler_failed", {
          conversation_id,
          error_type: trialErr instanceof Error ? trialErr.name : "unknown",
        });
      }
    }

    // --- MOBMEDICAL CLINIC FLOW HANDLERS (scheduling / pronto atendimento) ---
    // Only runs when the new toggles are enabled. Wrapped in try/catch so any
    // failure falls back to the existing behavior (send current text).
    if (clinicFlowActive) {
      try {
        const MAX_CLINIC_RELOOPS = 3;

        const callLLM = async (msgs: any[]): Promise<string> => {
          const safeMsgs = redactCpfCandidatesInHistory(msgs);
          if (agent.llm_provider === "claude") {
            const platformKey = requirePlatformLlmKey();
            const r = await fetchRedactedLlmPayload(
              withEconomyModelFallback(fetch),
              PLATFORM_LLM_ENDPOINT,
              {
                method: "POST",
                headers: {
                  Authorization: `Bearer ${platformKey}`,
                  "Content-Type": "application/json",
                },
              },
              {
                model: PLATFORM_LLM_MODEL,
                messages: safeMsgs,
                stream: false,
              },
            );
            if (!r.ok) {
              await r.body?.cancel();
              logEvent("platform_llm_retry_failed", { conversation_id, status: r.status });
              throw new Error(`Platform LLM ${r.status}`);
            }
            const j = await r.json();
            return j.choices?.[0]?.message?.content || "";
          } else if (agent.llm_provider === "openai") {
            const key = llmApiKey || Deno.env.get("OPENAI_API_KEY");
            const r = await fetchRedactedLlmPayload(
              withEconomyModelFallback(fetch),
              "https://api.openai.com/v1/chat/completions",
              {
                method: "POST",
                headers: { Authorization: `Bearer ${key}`, "Content-Type": "application/json" },
              },
              {
                model: resolveAgentOpenAiModel(agentRuntime),
                messages: safeMsgs,
              },
            );
            if (!r.ok) {
              await r.body?.cancel();
              logEvent("openai_retry_failed", { conversation_id, status: r.status });
              throw new Error(`OpenAI ${r.status}`);
            }
            const j = await r.json();
            return j.choices?.[0]?.message?.content || "";
          } else if (agent.llm_provider === "deepseek") {
            const modelMap: Record<string, string> = {
              "deepseek-v3": "deepseek-chat",
              "deepseek-v2": "deepseek-chat",
            };
            const requested = agent.llm_model || "deepseek-chat";
            const actual = modelMap[requested] || requested;
            const r = await fetchRedactedLlmPayload(
              fetch,
              "https://api.deepseek.com/v1/chat/completions",
              {
                method: "POST",
                headers: {
                  Authorization: `Bearer ${llmApiKey}`,
                  "Content-Type": "application/json",
                },
              },
              { model: actual, messages: safeMsgs },
            );
            if (!r.ok) {
              await r.body?.cancel();
              logEvent("deepseek_retry_failed", { conversation_id, status: r.status });
              throw new Error(`DeepSeek ${r.status}`);
            }
            const j = await r.json();
            return j.choices?.[0]?.message?.content || "";
          }
          return "";
        };

        const stripClinicMarkers = (t: string): string =>
          t
            .replace(/^[ \t]*GET_SPECIALTIES[ \t]*$/gim, "")
            .replace(/^[ \t]*GET_DAYS:[^\n]*$/gim, "")
            .replace(/^[ \t]*GET_TIMES:[^\n]*$/gim, "")
            .replace(/^[ \t]*CREATE_CONSULTATION:[^\n]*$/gim, "")
            .replace(/^[ \t]*SEND_MAGIC_LINK[ \t]*$/gim, "")
            .replace(/\n{3,}/g, "\n\n")
            .trim();

        const ensurePatient = async (
          cpfDigits: string,
          leadData: any,
        ): Promise<{ ok: true } | { ok: false; error: string }> => {
          try {
            const payload: any = {
              name:
                (leadData?.name && String(leadData.name).trim()) || cleanContactName || "Paciente",
              cpf: cpfDigits,
              phone: normalizePhone(contact_number),
            };
            if (leadData?.email) payload.email = leadData.email;
            if (leadData?.birth_date) payload.birth_date = leadData.birth_date;
            if (leadData?.gender) payload.gender = leadData.gender;
            await mobmedical.createPatient(payload, clinicApiOverride);
            return { ok: true };
          } catch (e: any) {
            const status: number | undefined = e?.status;
            const rawText = String(e?.raw || "").toLowerCase();
            const msgText = String(e?.message || "").toLowerCase();
            const dupSignals = /existe|já|jae|cadastrad|duplicad|already/;
            const isDup =
              status === 400 || status === 409 || dupSignals.test(rawText + " " + msgText);
            if (isDup) return { ok: true };
            return { ok: false, error: e?.message || "erro desconhecido" };
          }
        };

        const conv: any[] = [...messages];
        let currentResponse = aiResponse;
        let currentClean = cleanResponse;

        for (let loop = 0; loop < MAX_CLINIC_RELOOPS; loop++) {
          const hasGetSpec = /^[ \t]*GET_SPECIALTIES[ \t]*$/im.test(currentResponse);
          const daysMatch = currentResponse.match(/^[ \t]*GET_DAYS:specialty=([^\s&]+)[ \t]*$/im);
          const timesMatch = currentResponse.match(
            /^[ \t]*GET_TIMES:specialty=([^&\s]+)&date=([0-9-]+)[ \t]*$/im,
          );
          const createMatch = currentResponse.match(
            /^[ \t]*CREATE_CONSULTATION:specialty=([^&\s]+)&date=([0-9-]+)&time=([0-9:]+)[ \t]*$/im,
          );
          const hasMagic = /^[ \t]*SEND_MAGIC_LINK[ \t]*$/im.test(currentResponse);

          const anyMarker = hasGetSpec || daysMatch || timesMatch || createMatch || hasMagic;
          const WAIT_PHRASE =
            /(um\s+momento|s[óo]\s+um\s+instante|aguarde|vou\s+(verificar|consultar|checar)|verificando|checando|deixa\s+eu\s+(verificar|consultar))/i;
          if (!anyMarker) {
            if (WAIT_PHRASE.test(currentResponse)) {
              const waitSys =
                "[SYSTEM: você disse ao lead que iria verificar/aguardar, mas não emitiu o marcador. Emita AGORA, em linha própria e nesta mesma resposta, o marcador correspondente ao próximo passo do agendamento (GET_SPECIALTIES / GET_DAYS:specialty=<id> / GET_TIMES:specialty=<id>&date=<YYYY-MM-DD> / CREATE_CONSULTATION:specialty=<id>&date=<YYYY-MM-DD>&time=<HH:MM> / SEND_MAGIC_LINK). Não escreva texto de espera sem o marcador.]";
              conv.push({ role: "assistant", content: currentResponse });
              conv.push({ role: "system", content: waitSys });
              try {
                currentResponse = await callLLM(conv);
              } catch (llmErr) {
                logEvent("clinic_wait_reloop_llm_failed", {
                  conversation_id,
                  error_type: llmErr instanceof Error ? llmErr.name : "unknown",
                });
                break;
              }
              currentClean = currentResponse
                .replace(/TRANSFER_LEAD/g, "")
                .replace(/END_CONVERSATION/g, "")
                .replace(/SEND_REGISTRATION_LINK/g, "")
                .replace(/CREATE_CLINIC_ACCOUNT/g, "")
                .trim();
              currentClean = stripPlanCheckoutMarker(currentClean);
              continue;
            }
            break;
          }

          const { data: convRowLD } = await supabase
            .from("conversations")
            .select("lead_data")
            .eq("id", conversation_id)
            .single();
          const ld = (convRowLD?.lead_data as any) || {};
          const cpf = String(ld?.cpf || "").replace(/\D/g, "");

          let sysMsg = "";
          let finalize = false;

          try {
            if (hasGetSpec) {
              // Fonte única: lista ao vivo da LSX + regra única de preço (clinic-catalog.ts).
              const specs = await liveSpecialtiesCache.get(clinicApiOverride?.base ?? "", () =>
                mobmedical.listSpecialties(clinicApiOverride),
              );
              const listStr = formatSpecialtiesForAgent(specs);
              sysMsg = `[SYSTEM: especialidades disponíveis:\n${listStr}\nApresente ao lead de forma natural (sem expor ids). Após a escolha, emita GET_DAYS:specialty=<id> em linha própria.]`;
            } else if (daysMatch) {
              const specId = daysMatch[1];
              const days = await mobmedical.listBusinessDays(
                { specialty: specId, patient_cpf: cpf || undefined },
                clinicApiOverride,
              );
              const daysStr = normalizeSlots(days).join(", ");
              sysMsg = `[SYSTEM: dias disponíveis para a especialidade ${specId}: ${daysStr}. Apresente ao lead e após a escolha emita GET_TIMES:specialty=${specId}&date=<YYYY-MM-DD> em linha própria.]`;
            } else if (timesMatch) {
              const specId = timesMatch[1];
              const date = timesMatch[2];
              const times = await mobmedical.listAvailableTimes(
                { specialty: specId, date, patient_cpf: cpf || undefined },
                clinicApiOverride,
              );
              const timesStr = normalizeSlots(times).join(", ");
              sysMsg = `[SYSTEM: horários disponíveis em ${date}: ${timesStr}. Apresente ao lead e após a escolha emita CREATE_CONSULTATION:specialty=${specId}&date=${date}&time=<HH:MM> em linha própria.]`;
            } else if (createMatch && schedulingEnabled) {
              const specId = createMatch[1];
              const date = createMatch[2];
              const timeRaw = createMatch[3];
              if (!cpf) {
                sysMsg = `[SYSTEM: falta o CPF do paciente antes de agendar — peça o CPF antes de tentar de novo.]`;
              } else {
                const ep = await ensurePatient(cpf, ld);
                if (!ep.ok) {
                  sysMsg = `[SYSTEM: não foi possível agendar (${ep.error.slice(0, 120)}). Peça desculpas e ofereça tentar outro horário.]`;
                } else {
                  try {
                    const result = await mobmedical.createConsultation(
                      {
                        patient_cpf: cpf,
                        specialty_id: specId,
                        date,
                        time: timeRaw,
                        is_paid: false,
                      },
                      clinicApiOverride,
                    );
                    try {
                      const timeShort = timeRaw.length >= 5 ? timeRaw.slice(0, 5) : timeRaw;
                      const startIso = `${date}T${timeShort}:00-03:00`;
                      await supabase.from("appointments").insert({
                        agent_id: agent.id,
                        user_id: agentFull?.user_id,
                        conversation_id,
                        device_id: device.id,
                        contact_number,
                        contact_name: cleanContactName,
                        start_time: startIso,
                        external_id:
                          result?.consultation_code ||
                          (result?.consultation_id != null ? String(result.consultation_id) : null),
                        status: "scheduled",
                      });
                    } catch (apptErr) {
                      logEvent("appointment_insert_failed", {
                        conversation_id,
                        error_type: apptErr instanceof Error ? apptErr.name : "unknown",
                      });
                    }
                    sysMsg = clinicBookingMessage();
                    finalize = true;
                  } catch (e: any) {
                    logEvent("appointment_create_failed", {
                      conversation_id,
                      error_type: e instanceof Error ? e.name : "unknown",
                    });
                    sysMsg =
                      "[SYSTEM: não foi possível agendar agora. Peça desculpas e ofereça tentar outro horário.]";
                  }
                }
              }
            } else if (hasMagic && prontoEnabled && magicLinkEnabled) {
              sysMsg = secureRegistrationUrl
                ? `[SYSTEM: por segurança, não gere acesso usando apenas CPF. Envie o link oficial de cadastro ${secureRegistrationUrl} e explique que credenciais previsíveis não são utilizadas.]`
                : "[SYSTEM: por segurança, não gere acesso usando apenas CPF. Informe que um atendente concluirá a verificação de identidade e emita TRANSFER_LEAD.]";
              finalize = true;
            } else {
              // marker present but not enabled by toggles — stop reloop
              break;
            }
          } catch (handlerErr) {
            logEvent("clinic_marker_handler_failed", {
              conversation_id,
              error_type: handlerErr instanceof Error ? handlerErr.name : "unknown",
            });
            break;
          }

          conv.push({ role: "assistant", content: currentResponse });
          conv.push({ role: "system", content: sysMsg });

          try {
            currentResponse = await callLLM(conv);
          } catch (llmErr) {
            logEvent("clinic_reloop_llm_failed", {
              conversation_id,
              error_type: llmErr instanceof Error ? llmErr.name : "unknown",
            });
            break;
          }

          currentClean = currentResponse
            .replace(/TRANSFER_LEAD/g, "")
            .replace(/END_CONVERSATION/g, "")
            .replace(/SEND_REGISTRATION_LINK/g, "")
            .replace(/CREATE_CLINIC_ACCOUNT/g, "")
            .trim();
          currentClean = stripPlanCheckoutMarker(currentClean);

          if (finalize) break;
        }

        aiResponse = currentResponse;
        cleanResponse = stripClinicMarkers(currentClean);
      } catch (clinicFlowErr) {
        logEvent("clinic_flow_failed", {
          conversation_id,
          error_type: clinicFlowErr instanceof Error ? clinicFlowErr.name : "unknown",
        });
      }
    }

    // --- Auto-format: preserve paragraph breaks for WhatsApp readability ---
    function prettifyForWhatsApp(text: string): string {
      let t = text.replace(/\r\n/g, "\n");
      t = t
        .replace(/\\r\\n/g, "\n")
        .replace(/\\n/g, "\n")
        .replace(/\\r/g, "\n");
      t = t.replace(/\n{3,}/g, "\n\n");
      t = t.replace(/([^\n])[ \t]+(?=(?:📅|⏰|📍|✅|💛|🎯|🗓️|🕐|📌))/gu, "$1\n\n");

      // Fallback: se o LLM devolveu tudo em um único bloco (sem \n\n) e o texto
      // tem várias frases, quebra em parágrafos após pontuação forte.
      // Usa [ \t] apenas — nunca \s — para não comer quebras de linha reais.
      if (!t.includes("\n\n") && t.length > 120) {
        const boundary = /([.!?…])[ \t]+(?=[A-Za-zÀ-ÿ\u{1F300}-\u{1FAFF}\u{2600}-\u{27BF}])/gu;
        if ((t.match(boundary) || []).length >= 1) {
          t = t.replace(boundary, "$1\n\n");
          // Reagrupa fragmento inicial muito curto (ex.: "Olá! 👋") com o próximo parágrafo
          t = t.replace(/^([^\n]{1,20}[.!?…])\n\n/u, "$1 ");
        }
      }

      return t.trim();
    }
    cleanResponse = prettifyForWhatsApp(cleanResponse);
    if (edenV2Enabled && looksLikeDiscountOffer(cleanResponse)) {
      // D4: the AI never offers discounts. Logged only during the first week.
      logEvent("eden_v2_discount_language_detected", { conversation_id });
    }

    // --- Programmatic transfer detection ---
    const questions = (config?.qualification_questions as any[]) || [];
    const userMessages = history.filter((m: any) => m.role === "user");
    const offset = agentFull?.type === "prospecting" ? 1 : 0;
    const answeredQuestions = userMessages.length - offset;
    const transferTrigger = agentFull?.transfer_trigger || "after_all_questions";

    // Check if conversation is already transferred — avoid duplicate transfers
    const { data: convStatus } = await supabase
      .from("conversations")
      .select("status")
      .eq("id", conversation_id)
      .single();
    const alreadyTransferred = convStatus?.status === "transferred";

    logEvent("transfer_eligibility_checked", {
      conversation_id,
      should_transfer: shouldTransfer,
      answered_questions: answeredQuestions,
      question_count: questions.length,
      trigger: transferTrigger,
      already_transferred: alreadyTransferred,
    });

    // Only trigger at the EXACT moment of completion (answeredQuestions === totalQuestions)
    // Not >= which would re-trigger on every subsequent message
    if (
      !shouldTransfer &&
      !alreadyTransferred &&
      transferTrigger === "after_all_questions" &&
      questions.length > 0 &&
      answeredQuestions === questions.length &&
      agentFull?.transfer_number
    ) {
      shouldTransfer = true;
      console.log("Transfer FORCED programmatically: exactly all questions answered this turn");
    }

    if (alreadyTransferred) {
      shouldTransfer = false;
      console.log("Skipping transfer: conversation already transferred");
    }

    // Rodada N2 (flag eva.vendas_handoff_resumo, OFF): resumo pronto para o consultor.
    let handoffBlock: string | null = null;
    if (shouldTransfer && economy.flags.handoffResumo) {
      try {
        const { data: handoffRow } = await supabase
          .from("conversations")
          .select("lead_data")
          .eq("id", conversation_id)
          .maybeSingle();
        const handoffLead = {
          ...((handoffRow?.lead_data as Record<string, unknown>) || {}),
          ...(receptiveTurn?.leadFields ?? {}),
        };
        handoffBlock = formatHandoffSummary(
          buildHandoffSummary({
            leadData: handoffLead,
            history,
            reason: receptiveTurn?.transferReason ?? decideSalesRoute(handoffLead).reason,
          }),
        );
      } catch (_) {
        handoffBlock = null;
      }
    }

    if (shouldTransfer && agentFull?.transfer_number && device) {
      // Bug 2 fix: Replace AI response with fixed closing message on transfer
      cleanResponse =
        "Perfeito! Vou passar suas informações para nossa equipe, que entrará em contato em breve. Obrigado pelo seu tempo!";
      logEvent("transfer_started", {
        conversation_id,
        device_id: device.id,
      });
      // userMessages and questions already declared above

      let perguntasRespostas = "";
      console.log(
        `Transfer mapping: ${questions.length} questions, ${userMessages.length} user messages, type=${agentFull.type}`,
      );
      questions.forEach((q: any, index: number) => {
        const offset = agentFull.type === "prospecting" ? 1 : 0;
        const answer = userMessages[index + offset];
        perguntasRespostas += `*${index + 1}. ${q.question}*\n→ ${answer?.content || "Não respondida"}\n`;
      });

      const template = config?.transfer_summary_template;
      let summary: string;
      if (template) {
        summary = template
          .replace(/\{\{nome_contato\}\}/g, cleanContactName || "Não informado")
          .replace(/\{\{telefone\}\}/g, contact_number)
          .replace(
            /\{\{data\}\}/g,
            new Date().toLocaleString("pt-BR", { timeZone: "America/Sao_Paulo" }),
          )
          .replace(/\{\{agente\}\}/g, agentFull.name || "");

        questions.forEach((q: any, index: number) => {
          const num = index + 1;
          const answer = userMessages[index + (agentFull.type === "prospecting" ? 1 : 0)];
          summary = summary
            .replace(new RegExp(`\\{\\{pergunta_${num}\\}\\}`, "g"), q.question || "")
            .replace(
              new RegExp(`\\{\\{resposta_${num}\\}\\}`, "g"),
              answer?.content || "Não respondida",
            );
        });

        summary = summary.replace(/\{\{perguntas_respostas\}\}/g, perguntasRespostas.trim());
      } else {
        summary = `*Novo lead qualificado* ✅\n\n`;
        summary += `*Nome:* ${cleanContactName || "Não informado"}\n`;
        summary += `*Telefone:* ${contact_number}\n`;
        summary += `*Data:* ${new Date().toLocaleString("pt-BR", { timeZone: "America/Sao_Paulo" })}\n`;
        summary += `*Agente:* ${agentFull.name}\n\n`;
        summary += `*Respostas do lead:*\n\n${perguntasRespostas}`;
      }
      if (handoffBlock)
        summary += `

${handoffBlock}`;
      // Detect indicated contact from last user message
      const lastUserMsg = userMessages[userMessages.length - 1]?.content || "";
      const phoneMatch = lastUserMsg.match(/\d{8,15}/);
      if (phoneMatch) {
        summary += `\n*Contato indicado pelo lead:* ${phoneMatch[0]}`;
        logEvent("transfer_indicated_contact_detected", { conversation_id });
      }

      const answeredQuestions = userMessages.length - (agentFull.type === "prospecting" ? 1 : 0);
      if (answeredQuestions < questions.length / 2) {
        summary += `\n*Observação:* Lead indicou que não é o decisor. Contato acima para follow-up.`;
        console.log("Added non-decision-maker observation to summary");
      }

      try {
        const transferNum = normalizePhone(agentFull.transfer_number);
        if (!transferNum) {
          throw new Error(`Invalid transfer number: ${agentFull.transfer_number}`);
        }

        const numbersToTry = buildTransferCandidates(agentFull.transfer_number);
        if (numbersToTry.length === 0) {
          throw new Error(`No valid transfer candidates for: ${agentFull.transfer_number}`);
        }

        logEvent("transfer_candidates_built", {
          conversation_id,
          candidate_count: numbersToTry.length,
          device_id: device.id,
        });

        let transferSuccess = false;
        let lastTransferStatus = "not_attempted";

        for (const numToTry of numbersToTry) {
          const transferRes = await sendAutomaticText(numToTry, summary, {
            source: "transfer",
            persistMessage: false,
            auditContent: "[Resumo de transferência enviado ao atendimento humano]",
          });
          const transferResText = JSON.stringify(transferRes.raw);
          const existsFlag = readTransferExistsFlag(transferResText);
          lastTransferStatus = `ok=${transferRes.ok},exists=${String(existsFlag)}`;

          if (transferRes.ok && existsFlag !== false) {
            transferSuccess = true;
            logEvent("transfer_provider_confirmed", { conversation_id, device_id: device.id });
            break;
          }

          if (existsFlag === false) {
            logEvent("transfer_destination_not_found", { conversation_id });
            continue;
          }

          logEvent("transfer_attempt_rejected", { conversation_id });
        }

        if (!transferSuccess) {
          throw new Error(`All transfer attempts failed. Last status: ${lastTransferStatus}`);
        }

        const { error: transferUpdateError } = await supabase
          .from("conversations")
          .update({ status: "transferred", agent_paused: true, paused_by: "ai" })
          .eq("id", conversation_id);

        if (transferUpdateError) throw transferUpdateError;
        const transferredLead = await createCrmLeadForTransfer(supabase, conversation_id);
        await recordSalesHandoff(supabase, {
          empresaId: empresa_id,
          leadId: leadIdFromTransfer(transferredLead),
          conversationId: conversation_id,
          reason: salesRouteReason,
        });

        logEvent("lead_transferred", { conversation_id, device_id: device.id });
      } catch (transferErr) {
        logEvent("lead_transfer_failed", {
          conversation_id,
          error_type: transferErr instanceof Error ? transferErr.name : typeof transferErr,
        });
      }
    } else if (shouldTransfer && !agentFull?.transfer_number) {
      // No external transfer number: hand off inside Eva. A human answers from the
      // Eva inbox/CRM on this same device. The CRM lead is created first; only with a
      // seller does the closing line go out (while the conversation is still active:
      // agent replies to a paused/transferred conversation are refused by the delivery
      // authority) and the AI stop. Without a lead the AI keeps the conversation and
      // never tells the customer that a person took over.
      const handoff = await handoffConversationInsideEva(supabase, conversation_id, async () => {
        try {
          await sendAutomaticReply(contact_number, IN_EVA_HANDOFF_MESSAGE);
        } catch (closingErr) {
          logEvent("in_eva_handoff_closing_message_failed", {
            conversation_id,
            error_type: closingErr instanceof Error ? closingErr.name : typeof closingErr,
          });
        }
      });
      if (handoff.ok) {
        if (handoffBlock) await appendLeadHandoffNote(supabase, handoff.lead, handoffBlock);
        cleanResponse = "";
        await recordSalesHandoff(supabase, {
          empresaId: empresa_id,
          leadId: leadIdFromTransfer(handoff.lead),
          conversationId: conversation_id,
          reason: salesRouteReason,
        });
        logEvent("lead_transferred_in_eva", { conversation_id, device_id: device?.id ?? null });
      } else if (handoff.reason === "status_update_failed") {
        // The lead exists and the closing line already went out: the AI stays quiet.
        cleanResponse = "";
        logEvent("lead_transfer_failed", {
          conversation_id,
          device_id: device?.id ?? null,
          error_type: "in_eva_status_update",
          error_code: handoff.errorCode,
          error_message: handoff.errorMessage,
        });
      } else {
        logEvent("in_eva_handoff_without_lead", {
          conversation_id,
          device_id: device?.id ?? null,
          agent_id: agent.id,
          error_code: handoff.errorCode,
          error_message: handoff.errorMessage,
        });
        if (!cleanResponse) {
          cleanResponse = "Entendi! Me conta um pouco mais para eu te ajudar da melhor forma.";
        }
      }
    }

    // --- END_CONVERSATION detection ---
    if (shouldEndConversation && !shouldTransfer) {
      console.log("END_CONVERSATION detected — closing conversation");
      await supabase.from("conversations").update({ status: "closed" }).eq("id", conversation_id);
    }

    // Always strip SEND_MEDIA tokens from visible text
    const mediaRegex = /SEND_MEDIA:([a-f0-9-]+)/gi;
    const mediaMatches = [...cleanResponse.matchAll(mediaRegex)];
    // Strip media tokens; collapse only spaces/tabs (preserve \n\n paragraph breaks for WhatsApp)
    cleanResponse = cleanResponse
      .replace(mediaRegex, "")
      .replace(/[ \t]{2,}/g, " ")
      .replace(/\n{3,}/g, "\n\n")
      .trim();

    // Bug 1 fix: Only process media sending if NOT a transfer
    if (!shouldTransfer && !forceTextOnlyReceptiveReply) {
      for (const match of mediaMatches) {
        const questionId = match[1];
        if (!config?.qualification_questions) continue;

        const qList = config.qualification_questions as any[];
        const question = qList.find((q: any) => q.id === questionId);
        if (!question?.media?.file_url) continue;

        const media = question.media;

        try {
          await sendAutomaticMedia(
            contact_number,
            media.file_url,
            media.file_type,
            media.offer_message || media.file_name || "",
          );
        } catch (mediaErr) {
          logEvent("agent_media_send_failed", {
            conversation_id,
            error_type: mediaErr instanceof Error ? mediaErr.name : "unknown",
          });
        }
      }

      // --- Programmatic media detection ---
      if (questions.length > 0 && mediaMatches.length === 0) {
        const lastAnsweredIndex = answeredQuestions - 1;

        console.log(
          `Media auto-detect: answeredQuestions=${answeredQuestions}, checking indices around ${lastAnsweredIndex}`,
        );

        for (let qi = 0; qi <= lastAnsweredIndex && qi < questions.length; qi++) {
          const q = questions[qi];
          if (!q?.media?.file_url) continue;

          const media = q.media;
          const sendCondition = media.send_condition || "always";

          const { data: existingMedia } = await supabase
            .from("messages")
            .select("id")
            .eq("conversation_id", conversation_id)
            .eq("media_url", media.file_url)
            .limit(1);

          if (existingMedia && existingMedia.length > 0) {
            console.log(`Media for Q${qi + 1} already sent, skipping`);
            continue;
          }

          let shouldSendMedia = false;

          if (sendCondition === "always") {
            shouldSendMedia = true;
          } else if (sendCondition === "positive_response" || sendCondition === "explicit_yes") {
            const answer = userMessages[qi + offset]?.content?.toLowerCase() || "";
            const negativeWords = [
              "não",
              "nao",
              "nunca",
              "jamais",
              "negativo",
              "sem interesse",
              "no",
            ];
            const isNegative = negativeWords.some((w) => answer.includes(w));
            shouldSendMedia = !isNegative && answer.length > 0;
          }

          if (shouldSendMedia) {
            logEvent("agent_media_auto_send_started", {
              conversation_id,
              question_index: qi + 1,
              media_type: media.file_type,
            });
            try {
              await sendAutomaticMedia(
                contact_number,
                media.file_url,
                media.file_type,
                media.offer_message || media.file_name || "",
              );

              console.log(`Media auto-sent successfully for Q${qi + 1}`);
            } catch (mediaErr) {
              logEvent("agent_auto_media_send_failed", {
                conversation_id,
                question_index: qi + 1,
                error_type: mediaErr instanceof Error ? mediaErr.name : "unknown",
              });
            }
          }
        }
      }
    } else {
      console.log("Skipping media processing: transfer in progress or text-only reactive scope");
    }

    if (!cleanResponse && !shouldTransfer && !shouldEndConversation) {
      cleanResponse = "Olá! Como posso ajudar você hoje?";
      logEvent("agent_response_fallback_used", {
        conversation_id,
        agent_id: agent.id,
      });
    }

    // A question asked in the middle of a chat registration step: the AI answered it, the
    // step comes right after so the registration goes on.
    if (cleanResponse && whatsappChatReminder && !shouldTransfer && !shouldEndConversation) {
      cleanResponse = `${cleanResponse}\n\n${whatsappChatReminder}`;
    }

    if (cleanResponse) {
      await sendAutomaticReply(contact_number, cleanResponse);
    }

    return new Response(JSON.stringify({ ok: true, response: cleanResponse || aiResponse }), {
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });
  } catch (error) {
    if (error instanceof ProviderError) {
      const retryable = error.category === "rate_limit" && error.outcome !== "unknown";
      logEvent("process_message_provider_delivery_finished", {
        outcome: error.outcome,
        category: error.category,
        retryable,
      });
      fail("process_message_delivery_failed", error.code || error.category, {
        status: retryable ? 429 : 200,
        context: { outcome: error.outcome, category: error.category, retryable },
      });

      if (!retryable) {
        return new Response(
          JSON.stringify({
            ok: true,
            delivery_outcome: error.outcome,
            provider_category: error.category,
          }),
          {
            status: 200,
            headers: { ...corsHeaders, "Content-Type": "application/json" },
          },
        );
      }

      return new Response(
        JSON.stringify({
          error: "Envio temporariamente limitado.",
          error_code: "provider_rate_limit",
        }),
        {
          status: 429,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        },
      );
    }

    if (error instanceof OpenAiRateLimitError) {
      // Sem crédito a espera é longa; limite por minuto passa em segundos e o
      // worker tenta de novo logo (inbound-worker-utils).
      const quotaExhausted = error.providerCode === "insufficient_quota";
      logEvent("process_message_openai_rate_limited", {
        retry_policy: quotaExhausted ? "delayed_quota" : "short_backoff",
        provider_code: error.providerCode,
      });
      fail(
        "process_message_llm_failed",
        quotaExhausted ? "openai_quota_exhausted" : "openai_rate_limited",
        { status: 429 },
      );
      return new Response(
        JSON.stringify({
          error: "A capacidade do provedor de IA está temporariamente limitada.",
          error_code: quotaExhausted ? "openai_quota_exhausted" : "openai_rate_limited",
        }),
        {
          status: 429,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        },
      );
    }

    if (
      error instanceof LlmTimeoutError ||
      (error instanceof Error && error.name === "TimeoutError")
    ) {
      logEvent("process_message_llm_timeout", { timeout_ms: LLM_REQUEST_TIMEOUT_MS });
      fail("process_message_llm_failed", "llm_timeout", {
        status: 504,
        message:
          "A IA demorou mais de 30 segundos para responder; a resposta será tentada de novo.",
      });
      return new Response(
        JSON.stringify({
          error: "A IA demorou demais para responder.",
          error_code: "llm_timeout",
        }),
        { status: 504, headers: { ...corsHeaders, "Content-Type": "application/json" } },
      );
    }

    logEvent("process_message_failed", {
      error_type: error instanceof Error ? error.name : typeof error,
    });
    // Before this line the 500 only had the error class ("Error").
    fail("process_message_failed", failureReason(error, "unhandled_exception"), {
      status: 500,
      context: { error_type: error instanceof Error ? error.name : typeof error },
    });
    return new Response(JSON.stringify({ error: "Não foi possível processar a mensagem." }), {
      status: 500,
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });
  }
});
