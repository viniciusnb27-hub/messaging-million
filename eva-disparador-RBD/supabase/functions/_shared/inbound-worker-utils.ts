const BASE_AGENT_JOB_RETRY_DELAY_MS = 30_000;
export const MAX_AGENT_JOB_RETRY_DELAY_MS = 15 * 60_000;

export function computeAgentMessageRetryDelayMs(attemptCount: number): number {
  const normalizedAttempts = Number.isFinite(attemptCount)
    ? Math.max(1, Math.floor(attemptCount))
    : 1;
  const multiplier = 2 ** Math.max(0, normalizedAttempts - 1);
  return Math.min(MAX_AGENT_JOB_RETRY_DELAY_MS, BASE_AGENT_JOB_RETRY_DELAY_MS * multiplier);
}

// A provider 429 opens the chip circuit for 5 minutes (process-message,
// recordDeviceHealth). Retrying sooner hits the open circuit and burns an
// attempt, so a rate-limited job waits at least that long and then backs off.
export const PROVIDER_RATE_LIMIT_MIN_RETRY_DELAY_MS = 5 * 60_000;

export function computeAgentMessageRetryDelayMsForError(
  errorCategory: string,
  attemptCount: number,
): number {
  const delay = computeAgentMessageRetryDelayMs(attemptCount);
  switch (errorCategory) {
    case "process_message_provider_rate_limit":
      return Math.max(PROVIDER_RATE_LIMIT_MIN_RETRY_DELAY_MS, delay);
    case "process_message_openai_quota_exhausted":
      return OPENAI_QUOTA_RETRY_DELAY_MS;
    case "process_message_openai_rate_limited":
      return Math.max(OPENAI_RATE_LIMIT_MIN_RETRY_DELAY_MS, delay * 2);
    default:
      return delay;
  }
}

// OpenAI sem crédito (insufficient_quota) não volta sozinha em minutos: a nova
// tentativa fica para daqui a 4 horas.
export const OPENAI_QUOTA_RETRY_DELAY_MS = 4 * 60 * 60 * 1_000;
// Limite por minuto da OpenAI (rate_limit_exceeded) passa em segundos. Antes
// esse caso também esperava 4 horas: com muitas respostas chegando juntas, o
// cliente ficava horas sem resposta. Agora espera 1 minuto e vai dobrando.
export const OPENAI_RATE_LIMIT_MIN_RETRY_DELAY_MS = 60_000;

export type LoopGuardMessage = {
  role: string;
  content: string | null;
  created_at: string | null;
};

// Proteção contra a Eva conversando com outro robô (resposta automática de
// empresa, outro agente). Um humano não recebe 20 respostas em 30 minutos nem
// manda a mesma frase 3 vezes seguidas, cada vez depois de ser respondido.
export const LOOP_GUARD_WINDOW_MS = 30 * 60_000;
export const LOOP_GUARD_MAX_REPLIES = 20;
export const LOOP_GUARD_REPEATED_INBOUND = 3;

const normalizeLoopText = (text: string | null) =>
  (text ?? "").normalize("NFD").replace(/[̀-ͯ]/g, "").toLowerCase().replace(/\s+/g, " ").trim();

/**
 * Devolve o motivo quando a conversa parece um laço entre robôs, ou null.
 * `messages` são as mensagens recentes da conversa, em qualquer ordem.
 */
export function detectAgentReplyLoop(
  messages: LoopGuardMessage[],
  nowMs: number,
): "too_many_replies" | "repeated_inbound" | null {
  const recent = messages
    .map((m) => ({ ...m, at: m.created_at ? Date.parse(m.created_at) : Number.NaN }))
    .filter((m) => Number.isFinite(m.at) && nowMs - m.at <= LOOP_GUARD_WINDOW_MS)
    .sort((a, b) => a.at - b.at);
  if (recent.filter((m) => m.role === "assistant").length >= LOOP_GUARD_MAX_REPLIES) {
    return "too_many_replies";
  }

  // As últimas mensagens do cliente iguais, com uma resposta da Eva entre cada uma.
  const repeated: string[] = [];
  let answeredSinceUser = false;
  for (let i = recent.length - 1; i >= 0; i--) {
    const m = recent[i];
    if (m.role === "assistant") {
      answeredSinceUser = true;
      continue;
    }
    if (m.role !== "user") continue;
    if (repeated.length > 0 && !answeredSinceUser) return null;
    repeated.push(normalizeLoopText(m.content));
    answeredSinceUser = false;
    if (repeated.length === LOOP_GUARD_REPEATED_INBOUND) break;
  }
  return repeated.length === LOOP_GUARD_REPEATED_INBOUND &&
    repeated[0] !== "" &&
    repeated.every((text) => text === repeated[0])
    ? "repeated_inbound"
    : null;
}

export type AgentMessageJobFailure = {
  errorCategory: string;
  safeError: string;
};

export function buildAgentMessageJobFailure(
  errorCategory: string,
  status?: number | null,
): AgentMessageJobFailure {
  switch (errorCategory) {
    case "missing_message":
      return {
        errorCategory,
        safeError: "A mensagem de entrada não está mais disponível.",
      };
    case "missing_conversation":
      return {
        errorCategory,
        safeError: "A conversa vinculada ao job não está mais disponível.",
      };
    case "missing_agent":
      return {
        errorCategory,
        safeError: "O agente vinculado ao job não está mais disponível.",
      };
    case "missing_device":
      return {
        errorCategory,
        safeError: "O dispositivo vinculado ao job não está mais disponível.",
      };
    case "history_load_failed":
      return {
        errorCategory,
        safeError: "Não foi possível recarregar o histórico da conversa.",
      };
    case "process_message_http_error":
      return {
        errorCategory,
        safeError: `process-message respondeu com status ${status ?? 500}.`,
      };
    case "process_message_chip_unavailable":
      return {
        errorCategory,
        safeError: "Nenhum chip do grupo pôde enviar a resposta; nova tentativa quando um voltar.",
      };
    case "process_message_openai_rate_limited":
      return {
        errorCategory,
        safeError: "A capacidade da OpenAI está limitada; nova tentativa foi adiada.",
      };
    case "process_message_openai_quota_exhausted":
      return {
        errorCategory,
        safeError: "A OpenAI recusou por falta de crédito; nova tentativa em 4 horas.",
      };
    case "process_message_llm_timeout":
      return {
        errorCategory,
        safeError: "A IA demorou demais para responder; nova tentativa em seguida.",
      };
    case "process_message_invalid_response":
      return {
        errorCategory,
        safeError: "process-message retornou uma resposta inválida.",
      };
    case "process_message_unreachable":
      return {
        errorCategory,
        safeError: "Não foi possível acionar process-message internamente.",
      };
    case "process_message_credential_lookup_failed":
      return {
        errorCategory,
        safeError: "Não foi possível carregar as credenciais internas do agente.",
      };
    case "process_message_internal_authentication":
    case "process_message_internal_request_payload":
    case "process_message_internal_job_payload":
      return {
        errorCategory,
        safeError: "A chamada interna do agente falhou antes de gerar uma resposta.",
      };
    default:
      return {
        errorCategory: "internal_error",
        safeError: "Falha interna ao processar o job de mensagem.",
      };
  }
}

// Lote do process-message-worker por chamada. O agendador pede 1 job por vez;
// o worker usa pelo menos o lote configurado e segue reservando lotes até o
// orçamento de tempo (o agendador corta a chamada em 60 s).
export const WORKER_DEFAULT_BATCH_SIZE = 10;
export const WORKER_MAX_BATCH_SIZE = 25;
export const WORKER_DEFAULT_BUDGET_MS = 15_000;
export const WORKER_MAX_BUDGET_MS = 20_000;

const finiteOrNull = (value: unknown): number | null => {
  if (value === null || value === undefined || value === "") return null;
  const numeric = typeof value === "number" ? value : Number(value);
  return Number.isFinite(numeric) ? Math.floor(numeric) : null;
};

export function resolveWorkerBatchPlan(
  requestedLimit: unknown,
  envBatchSize: unknown,
  envBudgetMs: unknown,
): { batchSize: number; budgetMs: number } {
  const configured = finiteOrNull(envBatchSize) ?? WORKER_DEFAULT_BATCH_SIZE;
  const requested = finiteOrNull(requestedLimit) ?? 0;
  const batchSize = Math.max(1, Math.min(WORKER_MAX_BATCH_SIZE, Math.max(configured, requested)));
  const budget = finiteOrNull(envBudgetMs) ?? WORKER_DEFAULT_BUDGET_MS;
  return { batchSize, budgetMs: Math.max(0, Math.min(WORKER_MAX_BUDGET_MS, budget)) };
}
