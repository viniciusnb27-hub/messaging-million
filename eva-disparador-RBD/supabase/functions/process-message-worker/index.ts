import { createClient, type SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import {
  buildAgentMessageJobFailure,
  computeAgentMessageRetryDelayMsForError,
  detectAgentReplyLoop,
  LOOP_GUARD_MAX_REPLIES,
  LOOP_GUARD_WINDOW_MS,
  type LoopGuardMessage,
  resolveWorkerBatchPlan,
} from "../_shared/inbound-worker-utils.ts";
import {
  corsHeaders as buildCorsHeaders,
  fetchWithTimeout,
  handlePreflight,
  HttpError,
  logEvent,
  requireInternalOrServiceRoleRequest,
  runtimeServiceCredentials,
} from "../_shared/request-security.ts";
import { evaluateSalesOrchestratorShadow } from "../_shared/sales-orchestrator-shadow.ts";
import { resolveSalesConsentStatus } from "../_shared/sales-consent.ts";
import { hasCampaignReplyContext } from "../_shared/campaignReply.ts";
import { isConversationDisinterest } from "../_shared/optout.ts";
import { createTelemetry } from "../_shared/telemetry.ts";
import { failureLogger } from "../_shared/failure-log.ts";

const fail = failureLogger("process-message-worker");
import { resolveRuntimeReleaseSourceSha } from "../_shared/release-source-provenance.ts";
import { burstWaitMs, burstWindowMs } from "../_shared/llm-economy.ts";
import { loadLlmEconomyContext, recordLlmUsage } from "../_shared/llm-economy-store.ts";

const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));

const AGENT_COLS = "id, user_id, status, type, prompt_compiled, llm_provider, llm_model";

type AgentMessageJob = {
  id: string;
  incoming_message_id: string;
  conversation_id: string;
  agent_id: string;
  device_id: string | null;
  attempt_count: number;
  claim_token: string | null;
  trace_id?: string | null;
};

async function resolveDeviceEmpresaId(
  supabase: any,
  deviceId: string | null,
): Promise<string | null> {
  if (!deviceId) return null;
  try {
    const { data, error } = await supabase
      .from("device_empresa_assignments")
      .select("empresa_id")
      .eq("device_id", deviceId)
      .is("released_at", null)
      .maybeSingle();
    return !error && typeof data?.empresa_id === "string" ? data.empresa_id : null;
  } catch {
    return null;
  }
}

function clampClaimLimit(value: unknown): number {
  const numeric = typeof value === "number" ? value : Number(value ?? 5);
  if (!Number.isFinite(numeric)) return 5;
  return Math.max(1, Math.min(25, Math.floor(numeric)));
}

function readRequestedJobId(payload: unknown): string | null {
  if (!payload || typeof payload !== "object" || Array.isArray(payload)) return null;
  const jobId = (payload as Record<string, unknown>).job_id;
  if (jobId === undefined) return null;
  if (
    typeof jobId !== "string" ||
    !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(jobId)
  ) {
    throw new HttpError(400, "invalid_job_id", "Identificador de job inválido.");
  }
  return jobId;
}

async function markSucceeded(supabase: any, jobId: string, workerId: string): Promise<void> {
  const { error } = await supabase
    .from("agent_message_jobs")
    .update({
      status: "succeeded",
      claimed_at: null,
      claim_token: null,
      safe_error: null,
      error_category: null,
      updated_at: new Date().toISOString(),
    })
    .eq("id", jobId)
    .eq("claim_token", workerId);
  if (error) throw error;
}

async function markFailed(
  supabase: any,
  job: AgentMessageJob,
  workerId: string,
  errorCategory: string,
  status?: number | null,
): Promise<void> {
  const failure = buildAgentMessageJobFailure(errorCategory, status);
  const retryDelayMs = computeAgentMessageRetryDelayMsForError(errorCategory, job.attempt_count);
  const nextAttemptAt = new Date(Date.now() + retryDelayMs).toISOString();

  const { error } = await supabase
    .from("agent_message_jobs")
    .update({
      status: "failed",
      claimed_at: null,
      claim_token: null,
      next_attempt_at: nextAttemptAt,
      error_category: failure.errorCategory,
      safe_error: failure.safeError,
      updated_at: new Date().toISOString(),
    })
    .eq("id", job.id)
    .eq("claim_token", workerId);
  if (error) throw error;

  logEvent("process_message_worker_job_failed", {
    job_id: job.id,
    error_category: failure.errorCategory,
    status,
  });
  fail("agent_reply_job_failed", failure.errorCategory, {
    status: status ?? null,
    context: { job_id: job.id, attempt: job.attempt_count },
  });
}

/**
 * Há mensagem do cliente mais nova que a deste job? Não pula quando este job
 * já tem envio registrado no outbox: aí o process-message precisa rodar para
 * recuperar o que já saiu (recoverAgentJobDeliveries).
 */
async function hasNewerCustomerMessage(
  supabase: SupabaseClient,
  job: AgentMessageJob,
  conversationId: string,
  createdAt: string | null | undefined,
): Promise<boolean> {
  if (!createdAt) return false;
  const { data: newer, error } = await supabase
    .from("messages")
    .select("id")
    .eq("conversation_id", conversationId)
    .eq("role", "user")
    .gt("created_at", createdAt)
    .limit(1);
  if (error || (newer ?? []).length === 0) return false;
  if (job.attempt_count <= 1) return true;
  const { data: sent, error: outboxError } = await supabase
    .from("message_delivery_outbox")
    .select("id")
    .like("idempotency_key", `agent:${job.id}:%`)
    .limit(1);
  return !outboxError && (sent ?? []).length === 0;
}

async function detectConversationLoop(supabase: SupabaseClient, conversationId: string) {
  const since = new Date(Date.now() - LOOP_GUARD_WINDOW_MS).toISOString();
  const { data, error } = await supabase
    .from("messages")
    .select("role, content, created_at")
    .eq("conversation_id", conversationId)
    .gte("created_at", since)
    .order("created_at", { ascending: false })
    .limit(LOOP_GUARD_MAX_REPLIES * 3);
  // Sem leitura, segue como antes: a proteção nunca impede uma resposta por erro.
  if (error || !Array.isArray(data)) return null;
  return detectAgentReplyLoop(data as LoopGuardMessage[], Date.now());
}

async function processJob(
  supabase: any,
  job: AgentMessageJob,
  workerId: string,
  serviceRoleToken: string,
  projectUrl: string,
): Promise<"succeeded" | "failed"> {
  const telemetry = await createTelemetry({
    supabase,
    empresaId: await resolveDeviceEmpresaId(supabase, job.device_id),
    traceId: job.trace_id,
    component: "worker.agent_messages",
    correlationId: job.id,
  });
  const workerSpan = await telemetry.span("queue.job.process");
  await workerSpan.event("queue.job.claimed", { attributes: { attempt: job.attempt_count } });
  const { data: incomingMessage, error: messageError } = await supabase
    .from("messages")
    .select("id, content, created_at")
    .eq("id", job.incoming_message_id)
    .maybeSingle();
  if (messageError || !incomingMessage) {
    await markFailed(supabase, job, workerId, "missing_message");
    return "failed";
  }

  const { data: conversation, error: conversationError } = await supabase
    .from("conversations")
    .select(
      "id, empresa_id, agent_id, device_id, instance_name, contact_number, contact_name, status, agent_paused",
    )
    .eq("id", job.conversation_id)
    .maybeSingle();
  if (conversationError || !conversation) {
    await markFailed(supabase, job, workerId, "missing_conversation");
    return "failed";
  }

  const { data: agent, error: agentError } = await supabase
    .from("agents")
    .select(AGENT_COLS)
    .eq("id", conversation.agent_id ?? job.agent_id)
    .maybeSingle();
  if (agentError || !agent) {
    await markFailed(supabase, job, workerId, "missing_agent");
    return "failed";
  }

  const deviceId = conversation.device_id ?? job.device_id;
  const campaignReplyContext =
    agent.type === "prospecting" && deviceId
      ? await hasCampaignReplyContext(supabase, {
          agentId: agent.id,
          deviceId,
          conversationId: conversation.id,
        })
      : false;

  if (
    (agent.type !== "receptive" && !campaignReplyContext) ||
    agent.status !== "active" ||
    conversation.agent_paused === true ||
    conversation.status !== "active"
  ) {
    await markSucceeded(supabase, job.id, workerId);
    logEvent("process_message_worker_job_skipped", {
      job_id: job.id,
      agent_id: agent.id,
      reason:
        agent.type !== "receptive" && !campaignReplyContext
          ? "non_receptive_agent_without_campaign_context"
          : agent.status !== "active"
            ? "inactive_agent"
            : conversation.agent_paused
              ? "conversation_paused"
              : "conversation_not_active",
    });
    return "succeeded";
  }

  if (!deviceId) {
    await markFailed(supabase, job, workerId, "missing_device");
    return "failed";
  }

  const { data: device, error: deviceError } = await supabase
    .from("devices")
    .select("id, instance_name")
    .eq("id", deviceId)
    .maybeSingle();
  if (deviceError || !device) {
    await markFailed(supabase, job, workerId, "missing_device");
    return "failed";
  }

  // Mensagens picadas: o cliente que manda várias mensagens seguidas recebe uma
  // resposta só. Se já chegou outra mensagem do cliente depois desta, o job da
  // mais nova responde a todas (o histórico traz todas) e este termina sem
  // chamar o LLM. Vale sempre: responder à mensagem antiga gerava uma resposta
  // a mais, fora de contexto (inclusive na nova tentativa de um job que falhou
  // depois de a mensagem mais nova já ter sido respondida). A flag
  // eva.llm_juntar_mensagens só acrescenta a espera da janela antes de olhar.
  const economy = await loadLlmEconomyContext(supabase, conversation.empresa_id, conversation.id);
  const windowMs = burstWindowMs(economy.flags);
  if (windowMs !== null) {
    const waitMs = burstWaitMs(incomingMessage.created_at ?? null, Date.now(), windowMs);
    if (waitMs > 0) await sleep(waitMs);
  }
  // Uma recusa ("não quero", "sair") nunca cede: o process-message dela encerra a
  // conversa como antes, mesmo que o cliente tenha mandado outra mensagem logo depois.
  const incomingIsRefusal = isConversationDisinterest(
    typeof incomingMessage.content === "string" ? incomingMessage.content : "",
  );
  if (
    !incomingIsRefusal &&
    (await hasNewerCustomerMessage(supabase, job, conversation.id, incomingMessage.created_at))
  ) {
    await recordLlmUsage(supabase, economy, {
      empresaId: conversation.empresa_id,
      conversationId: conversation.id,
      agentId: agent.id,
      deviceId,
      jobId: job.id,
      incomingMessageId: incomingMessage.id,
      purpose: "reply",
      outcome: "merged_into_newer",
      economies: windowMs !== null ? ["juntar_mensagens"] : [],
    });
    await markSucceeded(supabase, job.id, workerId);
    logEvent("process_message_worker_job_merged", { job_id: job.id });
    await workerSpan.end({ state: "ok" });
    return "succeeded";
  }

  // Laço com outro robô: a Eva para de responder nesta conversa e um humano
  // assume pela Inbox. Não chama o LLM nem envia nada.
  const loopReason = await detectConversationLoop(supabase, conversation.id);
  if (loopReason) {
    const { error: pauseError } = await supabase
      .from("conversations")
      .update({ agent_paused: true, paused_by: "ai" })
      .eq("id", conversation.id)
      .eq("status", "active");
    if (pauseError) {
      await markFailed(supabase, job, workerId, "loop_guard_pause_failed");
      return "failed";
    }
    await markSucceeded(supabase, job.id, workerId);
    logEvent("process_message_worker_loop_guard", {
      job_id: job.id,
      conversation_id: conversation.id,
      reason: loopReason,
    });
    fail("agent_reply_loop_paused", loopReason, {
      message:
        "A Eva parou de responder uma conversa que parecia um robô falando com ela; um atendente precisa assumir pela Inbox.",
      context: { job_id: job.id, conversation_id: conversation.id },
    });
    await workerSpan.end({ state: "ok" });
    return "succeeded";
  }

  const { data: history, error: historyError } = await supabase
    .from("messages")
    .select("role, content")
    .eq("conversation_id", conversation.id)
    .not("content", "is", null)
    .neq("content", "")
    .order("created_at", { ascending: false })
    .limit(50);
  if (historyError) {
    await markFailed(supabase, job, workerId, "history_load_failed");
    return "failed";
  }
  await workerSpan.event("agent.context.loaded", {
    attributes: { history_messages: history?.length ?? 0 },
  });

  const salesOrchestratorMode = Deno.env.get("EVA_SALES_AUTONOMY_MODE") ?? "off";
  if (salesOrchestratorMode === "shadow" || salesOrchestratorMode === "fake") {
    const sourceSha = resolveRuntimeReleaseSourceSha();
    if (!sourceSha) {
      logEvent("process_message_worker_orchestrator_shadow_provenance_unresolved", {
        job_id: job.id,
        source_provenance: "unresolved",
        should_affect_legacy_flow: false,
      });
    } else {
      try {
        const shadowEvidence = evaluateSalesOrchestratorShadow({
          mode: salesOrchestratorMode,
          conversationId: conversation.id,
          incomingMessageId: incomingMessage.id,
          tenantId: agent.user_id ?? null,
          message: typeof incomingMessage.content === "string" ? incomingMessage.content : "",
          sourceKind: "process_message_worker",
          consentStatus: await resolveSalesConsentStatus(
            supabase,
            conversation.empresa_id,
            conversation.contact_number,
          ),
          currentState: conversation.status ?? "NEW",
        });

        const { error: shadowTraceError } = await supabase
          .from("eva_orchestrator_shadow_traces")
          .insert({
            trace_id: shadowEvidence.traceId,
            tenant_id: agent.user_id ?? null,
            conversation_id: conversation.id,
            incoming_message_id: incomingMessage.id,
            mode: shadowEvidence.mode,
            selected_agent: shadowEvidence.selectedAgent,
            auditor_agent: shadowEvidence.auditorAgent,
            auditor_customer_effect: false,
            should_affect_legacy_flow: false,
            intent: shadowEvidence.intent,
            sales_state: shadowEvidence.salesState,
            reason_codes: shadowEvidence.reasonCodes,
            risk_codes: shadowEvidence.riskCodes,
            message_fingerprint: shadowEvidence.messageFingerprint,
            covered_lives: shadowEvidence.coveredLives,
            product_mentions: shadowEvidence.productMentions,
            product_resolution: shadowEvidence.productResolution,
            handoff_receipt_status: shadowEvidence.handoff.receiptStatus,
            source_sha: sourceSha,
          });

        logEvent("process_message_worker_orchestrator_shadow", {
          job_id: job.id,
          trace_id: shadowEvidence.traceId,
          selected_agent: shadowEvidence.selectedAgent,
          intent: shadowEvidence.intent,
          persisted: !shadowTraceError,
          should_affect_legacy_flow: false,
        });
      } catch (_) {
        logEvent("process_message_worker_orchestrator_shadow_failed_open", {
          job_id: job.id,
          should_affect_legacy_flow: false,
        });
      }
    }
  }

  const processUrl = `${projectUrl}/functions/v1/process-message`;
  let response: Response;
  try {
    response = await fetchWithTimeout(
      processUrl,
      {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          Authorization: `Bearer ${serviceRoleToken}`,
          apikey: serviceRoleToken,
          "x-eva-job-id": job.id,
          "x-eva-agent-replies-enabled": "true",
          "x-eva-trace-id": telemetry.traceId,
        },
        body: "{}",
      },
      120_000,
    );
  } catch (_) {
    await workerSpan.end({ state: "error", errorCode: "process_message_unreachable" });
    await markFailed(supabase, job, workerId, "process_message_unreachable");
    return "failed";
  }

  let responseBody: Record<string, unknown> | null = null;
  try {
    responseBody = await response.json();
  } catch (_) {
    responseBody = null;
  }

  if (!response.ok) {
    const remoteErrorCode =
      typeof responseBody?.error_code === "string" ? responseBody.error_code : null;
    await markFailed(
      supabase,
      job,
      workerId,
      remoteErrorCode ? `process_message_${remoteErrorCode}` : "process_message_http_error",
      response.status,
    );
    await workerSpan.end({
      state: "error",
      errorCode: remoteErrorCode ?? "process_message_http_error",
    });
    return "failed";
  }

  if (responseBody?.ok !== true) {
    await markFailed(supabase, job, workerId, "process_message_invalid_response");
    await workerSpan.end({ state: "error", errorCode: "process_message_invalid_response" });
    return "failed";
  }

  await markSucceeded(supabase, job.id, workerId);
  await workerSpan.end({ state: "ok" });
  return "succeeded";
}

serve(async (req) => {
  const corsHeaders = buildCorsHeaders(req);
  const preflight = handlePreflight(req);
  if (preflight) return preflight;

  let processingStage = "authentication";

  try {
    await requireInternalOrServiceRoleRequest(req);
    const internalServiceRoleToken = runtimeServiceCredentials()[0];
    if (!internalServiceRoleToken) {
      throw new HttpError(500, "missing_configuration", "Missing service credential.");
    }

    const agentRepliesEnabled =
      Deno.env.get("AGENT_REPLIES_ENABLED") === "true" ||
      req.headers.get("x-eva-agent-replies-enabled") === "true";
    if (!agentRepliesEnabled) {
      logEvent("process_message_worker_skipped", { reason: "agent_replies_disabled" });
      return new Response(
        JSON.stringify({
          ok: true,
          claimed: 0,
          succeeded: 0,
          failed: 0,
          skipped: "agent_replies_disabled",
        }),
        { headers: { ...corsHeaders, "Content-Type": "application/json" } },
      );
    }

    processingStage = "request";
    const payload = await req.json().catch(() => ({}));
    const requestedJobId = readRequestedJobId(payload);
    const limit = requestedJobId
      ? 1
      : clampClaimLimit(payload?.limit ?? Deno.env.get("EVA_PROCESS_MESSAGE_WORKER_LIMIT"));
    const workerId = crypto.randomUUID();
    const projectUrl = new URL(req.url).origin;

    const supabase = createClient(
      Deno.env.get("SUPABASE_URL")!,
      Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
    );

    // Roteador de chips: respostas que esgotaram as tentativas porque nenhum chip pôde enviar
    // voltam para a fila quando um chip do grupo está saudável (flag eva.chips_roteador).
    // Sem a migration ou com erro, segue como antes.
    if (!requestedJobId) {
      processingStage = "revive_stuck_replies";
      await supabase
        .rpc("eva_chip_router_revive_stuck_replies", { p_limit: 25 })
        .then(undefined, () => undefined);
    }

    // Lotes: o agendador chama este worker um por vez, a cada 5 s, pedindo 1 job.
    // Para não ficar em ~12 respostas por minuto depois de um disparo, cada
    // chamada reserva um lote (EVA_PROCESS_MESSAGE_WORKER_LIMIT, padrão 10) e
    // continua reservando novos lotes enquanto houver fila e a chamada estiver
    // dentro do orçamento (EVA_PROCESS_MESSAGE_WORKER_BUDGET_MS, padrão 15 s; um lote que começa no fim do orçamento ainda cabe nos 60 s do agendador, já que a IA tem limite de 30 s).
    // Ordem por conversa e "um lead por vez" continuam garantidos pelo claim:
    // ele devolve no máximo um job por conversa, o mais antigo, e nenhum de
    // conversa que já tem job em processamento.
    const plan = requestedJobId
      ? { batchSize: 1, budgetMs: 0 }
      : resolveWorkerBatchPlan(
          limit,
          Deno.env.get("EVA_PROCESS_MESSAGE_WORKER_LIMIT"),
          Deno.env.get("EVA_PROCESS_MESSAGE_WORKER_BUDGET_MS"),
        );
    const startedAt = Date.now();
    let claimed = 0;
    let succeeded = 0;
    let failed = 0;
    let batches = 0;
    for (;;) {
      processingStage = "claim_jobs";
      const { data: jobs, error } = requestedJobId
        ? await supabase.rpc("claim_agent_message_job", {
            p_job_id: requestedJobId,
            p_worker_id: workerId,
          })
        : await supabase.rpc("claim_agent_message_jobs", {
            p_limit: plan.batchSize,
            p_worker_id: workerId,
          });
      if (error) throw error;
      const batch = (jobs ?? []) as AgentMessageJob[];
      if (batch.length === 0) break;
      batches += 1;
      claimed += batch.length;

      // Os jobs do lote são sempre de conversas diferentes, então rodam em
      // paralelo: o tempo do lote é o do job mais lento, não a soma. Um job que
      // lança erro fica "processing" e o claim o recupera em 10 minutos, como
      // antes; os outros seguem e a chamada ainda responde erro, como antes.
      processingStage = "process_job";
      const outcomes = await Promise.allSettled(
        batch.map((job) =>
          processJob(supabase, job, workerId, internalServiceRoleToken, projectUrl),
        ),
      );
      for (const outcome of outcomes) {
        if (outcome.status === "fulfilled" && outcome.value === "succeeded") succeeded += 1;
        else failed += 1;
      }
      const crashed = outcomes.find((outcome) => outcome.status === "rejected");
      if (crashed) throw (crashed as PromiseRejectedResult).reason;

      if (
        requestedJobId ||
        batch.length < plan.batchSize ||
        Date.now() - startedAt >= plan.budgetMs
      ) {
        break;
      }
    }

    return new Response(JSON.stringify({ ok: true, claimed, succeeded, failed, batches }), {
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });
  } catch (error) {
    const errorMessage = error instanceof Error ? error.message : "";
    const upstreamStatus = errorMessage.match(/\((\d{3})\)$/)?.[1];
    const errorCode =
      error instanceof HttpError
        ? error.code
        : upstreamStatus
          ? `internal_worker_${processingStage}_http_${upstreamStatus}`
          : `internal_worker_${processingStage}`;
    const responseStatus = error instanceof HttpError ? error.status : 500;
    logEvent("process_message_worker_failed", {
      error_type: error instanceof Error ? error.name : typeof error,
      error_code: errorCode,
    });
    fail("process_message_worker_failed", errorCode, { status: responseStatus });
    return new Response(
      JSON.stringify({
        error: "Não foi possível processar a fila de mensagens.",
        error_code: errorCode,
      }),
      { status: responseStatus, headers: { ...corsHeaders, "Content-Type": "application/json" } },
    );
  }
});
