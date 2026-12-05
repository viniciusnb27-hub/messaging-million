// Modelo economico das conversas: padrao gpt-6-luna (env OPENAI_ECONOMY_MODEL),
// com reserva automatica (OPENAI_ECONOMY_FALLBACK_MODELS, padrao vazia) se a
// OpenAI negar/nao achar o modelo. O gpt-4o-mini esta descontinuado: nao usar.

export const DEFAULT_ECONOMY_OPENAI_MODEL = "gpt-6-luna";
// Sem reserva por padrao: so ha reserva se a conta tiver outro modelo (OPENAI_ECONOMY_FALLBACK_MODELS).
export const DEFAULT_FALLBACK_OPENAI_MODELS: string[] = [];
// Dono (10/11/2026): os agentes usam só o gpt-6-luna. Outro modelo só entra pela env OPENAI_ALLOWED_MODELS.
export const DEFAULT_ALLOWED_OPENAI_MODELS = ["gpt-6-luna"];
export const ECONOMY_MODEL_HEADER = "x-eva-llm-model";

function readEnv(name: string): string | null {
  const deno = (globalThis as { Deno?: { env?: { get?: (key: string) => string | undefined } } })
    .Deno;
  const value = deno?.env?.get?.(name);
  return typeof value === "string" && value.trim() ? value.trim() : null;
}

export function getFallbackOpenAiModels(): string[] {
  const raw = readEnv("OPENAI_ECONOMY_FALLBACK_MODELS");
  const list = raw
    ? raw
        .split(",")
        .map((m) => m.trim())
        .filter(Boolean)
    : DEFAULT_FALLBACK_OPENAI_MODELS;
  return list;
}

export function getEconomyOpenAiModel(): string {
  return readEnv("OPENAI_ECONOMY_MODEL") ?? DEFAULT_ECONOMY_OPENAI_MODEL;
}

export const ECONOMY_OPENAI_MODEL = getEconomyOpenAiModel();

/**
 * The CRM's reactive and simulator paths use one predictable, economical
 * model.  Agent configuration remains an audit input, but cannot silently
 * raise the per-message cost by selecting a premium OpenAI model.
 */
export function resolveEconomyOpenAiModel(requestedModel?: string | null): string {
  // Troca por agente: vale se o modelo do agente estiver na lista permitida (env OPENAI_ALLOWED_MODELS).
  const requested = requestedModel?.trim();
  const allowedRaw = readEnv("OPENAI_ALLOWED_MODELS");
  const allowed = allowedRaw
    ? allowedRaw.split(",").map((m) => m.trim())
    : DEFAULT_ALLOWED_OPENAI_MODELS;
  if (requested && allowed.includes(requested)) return requested;
  return getEconomyOpenAiModel();
}

/** Modelos de raciocinio (familia gpt-5/gpt-6, o*) exigem max_completion_tokens e aceitam reasoning_effort. */
export function isReasoningFamilyModel(model: string): boolean {
  return /^(gpt-[5-9]|o\d)/i.test(model);
}

/**
 * Folga de raciocínio: nos modelos de raciocínio (gpt-6-luna) o teto de saída
 * (max_completion_tokens) vale para raciocínio + resposta. Um teto curto (ex.: 220 da economia
 * eva.llm_respostas_curtas) é todo gasto pensando e a resposta volta vazia. A folga só sobe o
 * teto: o tamanho da resposta continua vindo da instrução de resposta curta.
 */
export const REASONING_TOKEN_MARGIN = 1024;

export function outputTokenBudget(model: string, visibleTokens: number): number {
  return isReasoningFamilyModel(model) ? visibleTokens + REASONING_TOKEN_MARGIN : visibleTokens;
}

/** Mensagem segura quando o modelo não devolve resposta nem na segunda tentativa. */
export const EMPTY_LLM_REPLY_FALLBACK =
  "Desculpe, não consegui responder agora. Pode repetir sua mensagem? Se preferir, responda ATENDENTE para falar com uma pessoa.";

type Body = Record<string, unknown>;

/** Ajusta os parametros ao modelo: o mesmo corpo funciona no modelo padrao e nas reservas. */
export function adaptBodyForModel(source: Body, model: string): Body {
  const body: Body = { ...source, model };
  if (isReasoningFamilyModel(model)) {
    if (body.max_tokens !== undefined) {
      body.max_completion_tokens ??= body.max_tokens;
      delete body.max_tokens;
    }
    // Raciocinio baixo: resposta rapida (~3s) e barata (o padrao "medium" gasta tokens de saida).
    // Familia de raciocinio nao aceita temperature fora do padrao.
    delete body.temperature;
    body.reasoning_effort ??= readEnv("OPENAI_ECONOMY_REASONING_EFFORT") ?? "low";
  } else {
    if (body.max_completion_tokens !== undefined) {
      body.max_tokens ??= body.max_completion_tokens;
      delete body.max_completion_tokens;
    }
    delete body.reasoning_effort;
  }
  return body;
}

/** Erro que indica "este modelo nao serve para esta chave" (e nao falha do pedido em si). */
export function isModelUnavailableError(
  status: number,
  error: { code?: string | null; message?: string | null } | null,
): boolean {
  if (status === 404 || status === 403) return true;
  if (status !== 400) return false;
  const code = (error?.code ?? "").toLowerCase();
  const message = (error?.message ?? "").toLowerCase();
  if (code === "model_not_found" || code.startsWith("unsupported_")) return true;
  return (
    /model/.test(message) &&
    /(not supported|unsupported|does not exist|not found|access)/.test(message)
  );
}

async function readError(
  res: Response,
): Promise<{ code?: string | null; message?: string | null } | null> {
  try {
    const json = await res.clone().json();
    return { code: json?.error?.code ?? null, message: json?.error?.message ?? null };
  } catch {
    return null;
  }
}

function withModelHeader(res: Response, model: string): Response {
  const headers = new Headers(res.headers);
  headers.set(ECONOMY_MODEL_HEADER, model);
  return new Response(res.body, { status: res.status, statusText: res.statusText, headers });
}

/**
 * Envolve um fetch: para chamadas de chat com o modelo economico, adapta os
 * parametros e, se a OpenAI negar o modelo, repete a mesma chamada com
 * o modelo de reserva e registra um aviso (sem conteudo do cliente).  O modelo
 * realmente usado volta no cabecalho x-eva-llm-model.
 */
export function withEconomyModelFallback(fetcher: typeof fetch = fetch): typeof fetch {
  return (async (input: RequestInfo | URL, init?: RequestInit) => {
    let parsed: Body | null = null;
    if (typeof init?.body === "string") {
      try {
        const value = JSON.parse(init.body);
        if (value && typeof value === "object" && typeof value.model === "string") parsed = value;
      } catch {
        parsed = null;
      }
    }
    if (!parsed) return fetcher(input, init);

    const primary = String(parsed.model);
    const requestWith = (model: string) =>
      fetcher(input, { ...init, body: JSON.stringify(adaptBodyForModel(parsed!, model)) });

    let res = await requestWith(primary);
    if (res.ok) return withModelHeader(res, primary);

    let used = primary;
    for (const candidate of getFallbackOpenAiModels().filter((m) => m !== primary)) {
      const error = await readError(res);
      if (!isModelUnavailableError(res.status, error)) break;
      await res.body?.cancel().catch(() => undefined);
      console.warn(
        JSON.stringify({
          event: "openai_model_fallback",
          from: used,
          to: candidate,
          status: res.status,
          provider_code: error?.code ?? null,
        }),
      );
      res = await requestWith(candidate);
      used = candidate;
      if (res.ok) break;
    }
    if (!res.ok && isModelUnavailableError(res.status, await readError(res))) {
      // Alerta: o modelo nao responde e nao ha reserva que funcione.
      console.error(
        JSON.stringify({
          event: "openai_model_unavailable_no_fallback",
          model: used,
          status: res.status,
        }),
      );
    }
    return withModelHeader(res, used);
  }) as typeof fetch;
}

// Configuração de IA por agente, salva na tela de Agentes (frente W3) e lida pela RPC
// eva_agent_runtime_config (service_role). Só modelos econômicos; teto de tokens entre 50 e
// 1500; sem configuração, o modelo econômico (gpt-6-luna) e 400 tokens. A voz do agente só vale com a flag
// eva.agentes_voz_resposta ligada (a RPC já combina flag e escolha do agente).
export const ECONOMY_OPENAI_MODELS: readonly string[] = ["gpt-6-luna"];
export const DEFAULT_AGENT_MAX_TOKENS = 400;
const MIN_AGENT_MAX_TOKENS = 50;
const MAX_AGENT_MAX_TOKENS = 1500;

export type AgentRuntime = {
  configured: boolean;
  model: string;
  maxTokens: number;
  voiceEnabled: boolean;
};

export const DEFAULT_AGENT_RUNTIME: AgentRuntime = Object.freeze({
  configured: false,
  model: ECONOMY_OPENAI_MODEL,
  maxTokens: DEFAULT_AGENT_MAX_TOKENS,
  voiceEnabled: false,
});

export function normalizeAgentRuntime(raw: unknown): AgentRuntime {
  if (!raw || typeof raw !== "object") return DEFAULT_AGENT_RUNTIME;
  const row = raw as Record<string, unknown>;
  const model =
    typeof row.ai_model === "string" && ECONOMY_OPENAI_MODELS.includes(row.ai_model)
      ? row.ai_model
      : ECONOMY_OPENAI_MODEL;
  const tokens = Number(row.max_tokens);
  const maxTokens = Number.isFinite(tokens)
    ? Math.min(MAX_AGENT_MAX_TOKENS, Math.max(MIN_AGENT_MAX_TOKENS, Math.round(tokens)))
    : DEFAULT_AGENT_MAX_TOKENS;
  return {
    configured: row.configured === true,
    model,
    maxTokens,
    voiceEnabled: row.voice_enabled === true,
  };
}

type RpcClient = {
  rpc: (
    fn: string,
    args: Record<string, unknown>,
  ) => PromiseLike<{ data: unknown; error: unknown }>;
};

/** Lê a configuração do agente; qualquer falha devolve o padrão econômico. */
export async function loadAgentRuntime(
  service: RpcClient,
  empresaId: string | null | undefined,
  agentId: string | null | undefined,
): Promise<AgentRuntime> {
  if (!empresaId || !agentId) return DEFAULT_AGENT_RUNTIME;
  try {
    const { data, error } = await service.rpc("eva_agent_runtime_config", {
      p_empresa: empresaId,
      p_agent: agentId,
    });
    if (error) return DEFAULT_AGENT_RUNTIME;
    return normalizeAgentRuntime(data);
  } catch {
    return DEFAULT_AGENT_RUNTIME;
  }
}

export function resolveAgentOpenAiModel(runtime: AgentRuntime | null | undefined): string {
  const model = runtime?.model;
  return model && ECONOMY_OPENAI_MODELS.includes(model) ? model : ECONOMY_OPENAI_MODEL;
}

/** Teto de saída: o menor entre o do agente e o da economia (resposta curta / teto de custo). */
export function agentMaxTokens(
  runtime: AgentRuntime | null | undefined,
  economyMaxTokens: number | null,
): number {
  const agentCap = runtime?.maxTokens ?? DEFAULT_AGENT_MAX_TOKENS;
  return economyMaxTokens === null ? agentCap : Math.min(agentCap, economyMaxTokens);
}

/**
 * Voz da resposta do agente. Sem configuração na tela de Agentes, vale a regra de hoje
 * (eva_voice_reply_resolve). Com configuração, só com voz marcada E a flag
 * eva.agentes_voz_resposta ligada.
 */
export function agentVoiceAllowed(runtime: AgentRuntime | null | undefined): boolean {
  if (!runtime?.configured) return true;
  return runtime.voiceEnabled;
}
