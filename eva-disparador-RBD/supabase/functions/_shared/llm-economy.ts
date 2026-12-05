// Frente 2: medição de tokens e economias do atendimento por IA.
//
// Funções puras (sem I/O) usadas pelo process-message e pelo worker. Cada
// economia só vale quando a flag da empresa vem ligada em
// eva_llm_economy_context; flag ausente = comportamento antigo.

export type LlmEconomyFlags = {
  medicao?: Record<string, unknown>;
  juntarMensagens?: { window_ms?: number };
  respostaRegra?: Record<string, unknown>;
  promptCache?: Record<string, unknown>;
  memoriaResumida?: { recent_messages?: number; summarize_every?: number };
  tetoTokens?: { max_tokens_per_conversation_day?: number };
  respostasCurtas?: { max_output_tokens?: number };
  // Rodada da noite N2 (vendas): todas desligadas por padrão.
  objecoes?: Record<string, unknown>;
  simuladorPreco?: Record<string, unknown>;
  templatesFixos?: Record<string, unknown>;
  handoffResumo?: Record<string, unknown>;
  // Trem 47 (F13): conversa de venda. Todas desligadas por padrão.
  provaSocial?: Record<string, unknown>;
  audioSeguro?: Record<string, unknown>;
  perfilVivo?: Record<string, unknown>;
  foraHorario?: Record<string, unknown>;
};

export type ConversationMemory = {
  summary: string;
  summarizedUntil: string;
  summarizedMessages: number;
};

export type LlmEconomyContext = {
  flags: LlmEconomyFlags;
  conversationTokensToday: number;
  memory: ConversationMemory | null;
};

export const EMPTY_ECONOMY_CONTEXT: LlmEconomyContext = {
  flags: {},
  conversationTokensToday: 0,
  memory: null,
};

const isObject = (value: unknown): value is Record<string, unknown> =>
  !!value && typeof value === "object" && !Array.isArray(value);

export function parseEconomyContext(raw: unknown): LlmEconomyContext {
  if (!isObject(raw)) return EMPTY_ECONOMY_CONTEXT;
  const flagsRaw = isObject(raw.flags) ? raw.flags : {};
  const flags: LlmEconomyFlags = {};
  for (const key of [
    "medicao",
    "juntarMensagens",
    "respostaRegra",
    "promptCache",
    "memoriaResumida",
    "tetoTokens",
    "respostasCurtas",
    "objecoes",
    "simuladorPreco",
    "templatesFixos",
    "handoffResumo",
    "provaSocial",
    "audioSeguro",
    "perfilVivo",
    "foraHorario",
  ] as const) {
    if (isObject(flagsRaw[key])) (flags as Record<string, unknown>)[key] = flagsRaw[key];
  }
  const memoryRaw = isObject(raw.memory) ? raw.memory : null;
  const memory =
    memoryRaw &&
    typeof memoryRaw.summary === "string" &&
    memoryRaw.summary.trim() &&
    typeof memoryRaw.summarizedUntil === "string"
      ? {
          summary: memoryRaw.summary,
          summarizedUntil: memoryRaw.summarizedUntil,
          summarizedMessages: Number(memoryRaw.summarizedMessages) || 0,
        }
      : null;
  const tokens = Number(raw.conversationTokensToday);
  return {
    flags,
    conversationTokensToday: Number.isFinite(tokens) && tokens > 0 ? tokens : 0,
    memory,
  };
}

const clampInt = (value: unknown, fallback: number, min: number, max: number): number => {
  const n = typeof value === "number" ? value : Number(value);
  if (!Number.isFinite(n)) return fallback;
  return Math.max(min, Math.min(max, Math.floor(n)));
};

// --- Juntar mensagens picadas -------------------------------------------------

export const BURST_WINDOW_MIN_MS = 3_000;
export const BURST_WINDOW_DEFAULT_MS = 4_000;
export const BURST_WINDOW_MAX_MS = 5_000;

export function burstWindowMs(flags: LlmEconomyFlags): number | null {
  if (!flags.juntarMensagens) return null;
  return clampInt(
    flags.juntarMensagens.window_ms,
    BURST_WINDOW_DEFAULT_MS,
    BURST_WINDOW_MIN_MS,
    BURST_WINDOW_MAX_MS,
  );
}

/** Quanto ainda esperar para a janela da mensagem fechar (0 se já fechou). */
export function burstWaitMs(messageCreatedAt: string | null, nowMs: number, windowMs: number) {
  const created = messageCreatedAt ? Date.parse(messageCreatedAt) : Number.NaN;
  if (!Number.isFinite(created)) return 0;
  return Math.max(0, Math.min(windowMs, created + windowMs - nowMs));
}

// --- Resposta por regra ("ok", "obrigado", emoji) ----------------------------

export type TrivialKind = "thanks" | "ack";

const normalize = (text: string) =>
  text
    .normalize("NFD")
    .replace(/[̀-ͯ]/g, "")
    .toLowerCase()
    .replace(/[.!,;:~]+/g, " ")
    .replace(/\s+/g, " ")
    .trim();

const EMOJI_PART = /(?:\p{Extended_Pictographic}|\p{Emoji_Modifier}|‍|️)/gu;
const EMOJI_ONLY = /^(?:\p{Extended_Pictographic}|\p{Emoji_Modifier}|‍|️|\s)+$/u;
const THANKS =
  /^(muito |mt |mto )?(obrigad[oa]o?|obg|brigad[oa]|valeu|vlw|agradec[oi]o?|grat[oa])( mesmo| viu| demais)?$/;
const ACK =
  /^(ok|okay|oks|okk+|blz|beleza|certo|ta|ta bom|ta certo|tudo bem|tudo certo|entendi|entendido|show|perfeito|combinado|fechado|joia|top|massa|ah ta|aham|uhum|sim sim)$/;

/**
 * Mensagem que não precisa de LLM. Conservador: só quando a última fala da
 * Eva não fez pergunta (um "ok" depois de "posso mandar o link?" é um sim e
 * vai para o LLM) e a mensagem inteira é só agradecimento, confirmação ou emoji.
 */
export function classifyTrivialMessage(
  text: string | null | undefined,
  lastAssistantText: string | null | undefined,
): TrivialKind | null {
  if (!text || !lastAssistantText) return null;
  if (lastAssistantText.includes("?")) return null;
  const raw = text.trim();
  if (!raw || raw.length > 40) return null;
  const withoutEmoji = raw.replace(EMOJI_PART, "");
  const n = normalize(withoutEmoji);
  if (!n) return EMOJI_ONLY.test(raw) ? (/🙏/u.test(raw) ? "thanks" : "ack") : null;
  if (THANKS.test(n)) return "thanks";
  if (ACK.test(n)) return "ack";
  return null;
}

export const RULE_THANKS_REPLY = "Por nada! Se precisar de algo, é só me chamar. 😊";

// --- Memória resumida ---------------------------------------------------------

export type TimedMessage = {
  id?: string;
  role: string;
  content: string | null;
  created_at?: string | null;
};

export function memoryRecentCount(flags: LlmEconomyFlags): number | null {
  if (!flags.memoriaResumida) return null;
  return clampInt(flags.memoriaResumida.recent_messages, 8, 4, 20);
}

/** Divide o histórico (ordem cronológica) em antigas e as N mais recentes. */
export function splitHistoryForMemory<T extends TimedMessage>(history: T[], recent: number) {
  if (history.length <= recent) return { older: [] as T[], recent: history };
  return { older: history.slice(0, -recent), recent: history.slice(-recent) };
}

/** Mensagens antigas ainda fora do resumo salvo. */
export function messagesAfterSummary<T extends TimedMessage>(
  older: T[],
  memory: ConversationMemory | null,
): T[] {
  if (!memory) return older;
  const until = Date.parse(memory.summarizedUntil);
  if (!Number.isFinite(until)) return older;
  return older.filter((m) => {
    const at = m.created_at ? Date.parse(m.created_at) : Number.NaN;
    return !Number.isFinite(at) || at > until;
  });
}

export function shouldRefreshSummary(
  flags: LlmEconomyFlags,
  memory: ConversationMemory | null,
  pending: TimedMessage[],
): boolean {
  if (!flags.memoriaResumida || pending.length === 0) return false;
  if (!memory) return true;
  const every = clampInt(flags.memoriaResumida.summarize_every, 10, 2, 40);
  return pending.length >= every;
}

export const MEMORY_SUMMARY_INSTRUCTION =
  "Resuma a conversa de atendimento abaixo em até 8 linhas curtas, em português, para outro atendente continuar: quem é o cliente, o que quer, plano/produto discutido, objeções, o que já foi enviado (links, propostas) e o próximo passo combinado. Não inclua CPF, senha, cartão ou dados de saúde. Responda só o resumo.";

export function buildSummaryRequest(
  previousSummary: string | null,
  pending: TimedMessage[],
): Array<{ role: string; content: string }> {
  const transcript = pending
    .filter((m) => typeof m.content === "string" && m.content.trim())
    .map((m) => `${m.role === "assistant" ? "Eva" : "Cliente"}: ${m.content!.trim().slice(0, 800)}`)
    .join("\n");
  return [
    { role: "system", content: MEMORY_SUMMARY_INSTRUCTION },
    {
      role: "user",
      content: `${previousSummary ? `Resumo anterior:\n${previousSummary}\n\n` : ""}Novas mensagens:\n${transcript}`,
    },
  ];
}

export function memorySystemMessage(summary: string) {
  return {
    role: "system",
    content: `RESUMO DA CONVERSA ATÉ AQUI (mensagens antigas resumidas; as mais recentes vêm a seguir):\n${summary}`,
  };
}

// --- Teto de tokens e respostas curtas ---------------------------------------

export function tokenCapExceeded(context: LlmEconomyContext): boolean {
  const cap = context.flags.tetoTokens?.max_tokens_per_conversation_day;
  const limit = clampInt(cap, 0, 0, 10_000_000);
  return limit > 0 && context.conversationTokensToday > limit;
}

export const SHORT_REPLY_INSTRUCTION =
  "\n\nFORMATO DA RESPOSTA: WhatsApp. No máximo 3 frases curtas e no máximo uma pergunta por mensagem. Sem listas longas.";

export function shortReplyMaxTokens(flags: LlmEconomyFlags, capExceeded: boolean): number | null {
  if (!flags.respostasCurtas && !capExceeded) return null;
  return clampInt(flags.respostasCurtas?.max_output_tokens, 220, 80, 800);
}

// --- Prompt fixo para cache ---------------------------------------------------

/**
 * Prefixo idêntico entre turnos (prompt do agente + blocos fixos) primeiro,
 * histórico no meio e a parte que muda (data/hora, nome, instrução do turno)
 * por último: a OpenAI reaproveita o prefixo em cache (>= 1024 tokens).
 */
export function cacheFriendlyMessages(
  stablePrompt: string,
  dynamicPrompt: string,
  history: Array<{ role: string; content: unknown }>,
  memorySummary: string | null,
) {
  const messages: Array<{ role: string; content: unknown }> = [
    { role: "system", content: stablePrompt },
  ];
  if (memorySummary) messages.push(memorySystemMessage(memorySummary));
  messages.push(...history);
  if (dynamicPrompt.trim()) messages.push({ role: "system", content: dynamicPrompt.trim() });
  return messages;
}

export async function promptCacheKey(agentId: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(`eva:${agentId}`));
  return `eva-${Array.from(new Uint8Array(digest).slice(0, 12))
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("")}`;
}

// --- Medição -----------------------------------------------------------------

export type LlmUsageNumbers = {
  inputTokens: number;
  cachedInputTokens: number;
  outputTokens: number;
};

/** Lê `usage` no formato OpenAI (e DeepSeek, que usa prompt_cache_hit_tokens). */
export function extractUsage(data: unknown): LlmUsageNumbers {
  const usage = isObject(data) && isObject(data.usage) ? data.usage : {};
  const num = (v: unknown) => (typeof v === "number" && Number.isFinite(v) && v > 0 ? v : 0);
  const details = isObject(usage.prompt_tokens_details) ? usage.prompt_tokens_details : {};
  return {
    inputTokens: num(usage.prompt_tokens),
    cachedInputTokens: num(details.cached_tokens) || num(usage.prompt_cache_hit_tokens),
    outputTokens: num(usage.completion_tokens),
  };
}
