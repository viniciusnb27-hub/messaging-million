// Yatta Aquecimento: a mensagem num chip em aquecimento é tráfego do Automind (fica fora do
// funil), cliente (segue o funil) ou número novo (vai para "revisar": conversa e lead no funil, IA
// segurada até o dono ou o prazo). A decisão mora no banco (eva_warmup_inbound_decide, flag
// eva.aquecimento_observado); aqui ficam a regra barata (só sugestão), a fila do LLM curto (fora
// do webhook) e o fallback. Nunca derruba o webhook: erro do banco é cliente, nunca aquecimento.
type Client = {
  rpc: (
    fn: string,
    args: Record<string, unknown>,
  ) => PromiseLike<{ data: unknown; error: { code?: string } | null }>;
};

export type WarmupVerdict = "robot" | "human" | "unsure";
export type WarmupDecision = "warmup" | "review" | "customer" | "ignored";

const BUYING =
  /\b(mobi ?medical|telemedicina|plano|planos|pre[cç]o|valor|quanto|custa|contratar|assinar|assinatura|comprar|consulta|m[eé]dic[oa]|receita|exame|cart[aã]o|boleto|pix|cpf|cadastro|quero|interesse|informa[cç][aã]o|como funciona|dependente|empresa|cnpj)\b/i;
const SMALL_TALK =
  /^(oi+|ol[aá]|opa|e a[ií]|eai|bom dia|boa tarde|boa noite|tudo (bem|bom|certo|joia|tranquilo)|td bem|blz|beleza|show|top|massa|kk+|ha(ha)+|rs+|sim|n[aã]o|ok|okay|valeu|vlw|obrigad[oa]|tmj|tamo junto|que bom|legal|verdade|pois [eé]|nossa|aham|uhum|hoje (t[aá]|est[aá]) (calor|frio|quente)|e voc[eê]|como vai|saudades?|bom fim de semana|bom descanso|abra[cç]os?)[\s!?.,;:)(]*$/i;

/**
 * Regra barata para número novo num chip em aquecimento. Na dúvida, "unsure" (vira cliente).
 * "robot" só para papo curto e genérico de maturador, sem nada de compra.
 */
export function ruleVerdict(text: string | null | undefined): WarmupVerdict {
  const value = String(text ?? "").trim();
  if (!value) return "unsure";
  if (BUYING.test(value)) return "human";
  const stripped = value.replace(/\p{Extended_Pictographic}|️|‍/gu, "").trim();
  if (!stripped) return "robot"; // só emoji
  if (value.length <= 80) {
    const parts = stripped
      .split(/[\n,.!?;]+/)
      .map((part) => part.trim())
      .filter(Boolean);
    if (parts.length > 0 && parts.every((part) => SMALL_TALK.test(part))) return "robot";
  }
  return "unsure";
}

/** LGPD: a tabela do aquecimento nunca guarda CPF, cartão, código ou telefone digitado. */
export function redactDigits(text: string | null | undefined): string | null {
  const value = String(text ?? "").trim();
  if (!value) return null;
  return value.replace(/\d[\d.\-\s/]{4,}\d/g, "[número]").slice(0, 1000);
}

export type LlmClassifier = (text: string) => Promise<WarmupVerdict>;

/** LLM curto: uma palavra, 3 tokens, 4 s. Qualquer falha = "unsure". */
export function platformLlmClassifier(
  apiKey: string | null,
  options: { endpoint: string; model: string; fetcher?: typeof fetch; timeoutMs?: number },
): LlmClassifier | null {
  if (!apiKey) return null;
  const fetcher = options.fetcher ?? fetch;
  return async (text) => {
    try {
      const response = await fetcher(options.endpoint, {
        method: "POST",
        headers: { authorization: `Bearer ${apiKey}`, "content-type": "application/json" },
        signal: AbortSignal.timeout(options.timeoutMs ?? 4_000),
        body: JSON.stringify({
          model: options.model,
          max_tokens: 3,
          temperature: 0,
          messages: [
            {
              role: "system",
              content:
                "Classifique a mensagem de WhatsApp recebida por um chip de vendas de telemedicina. " +
                "Responda só ROBO se for papo genérico de aquecimento/maturação de chip entre robôs " +
                "(cumprimentos, conversa vazia, sem pedido). Responda HUMANO se puder ser uma pessoa " +
                "real, cliente ou alguém pedindo algo. Na dúvida, HUMANO.",
            },
            { role: "user", content: text.slice(0, 500) },
          ],
        }),
      });
      if (!response.ok) return "unsure";
      const data = (await response.json()) as {
        choices?: Array<{ message?: { content?: string } }>;
      };
      const answer = String(data.choices?.[0]?.message?.content ?? "")
        .trim()
        .toUpperCase();
      if (answer.startsWith("ROBO") || answer.startsWith("ROBÔ")) return "robot";
      if (answer.startsWith("HUMANO")) return "human";
      return "unsure";
    } catch {
      return "unsure";
    }
  };
}

export type WarmupInboundInput = {
  deviceId: string;
  phone: string;
  direction: "in" | "out";
  text?: string | null;
  externalId?: string | null;
};

/**
 * Pergunta ao banco (uma chamada, sem LLM). A regra barata vai só como sugestão para o item de
 * revisar; quem decide é o banco, e o LLM roda depois, na fila (classifyWarmupReviewQueue).
 */
export async function decideWarmupInbound(
  client: Client,
  input: WarmupInboundInput,
): Promise<{ decision: WarmupDecision; reason: string; observedId?: string | null }> {
  try {
    const { data, error } = await client.rpc("eva_warmup_inbound_decide", {
      p_device_id: input.deviceId,
      p_phone: input.phone,
      p_direction: input.direction,
      p_text: redactDigits(input.text),
      p_external_id: input.externalId ?? null,
      p_verdict: input.direction === "in" ? ruleVerdict(input.text) : null,
    });
    if (error) return unavailable(input);
    const receipt = (data ?? {}) as { decision?: string; reason?: string; observedId?: string };
    const decision = receipt.decision;
    if (decision === "warmup" || decision === "review" || decision === "ignored") {
      return {
        decision,
        reason: receipt.reason ?? decision,
        observedId: receipt.observedId ?? null,
      };
    }
    return { decision: "customer", reason: receipt.reason ?? "customer" };
  } catch {
    return unavailable(input);
  }
}

/** Liga o item de revisar à conversa e pausa a IA. Falha = não segura (a IA responde). */
export async function holdWarmupReview(
  client: Client,
  observedId: string,
  conversationId: string,
  messageId: string,
): Promise<boolean> {
  try {
    const { data, error } = await client.rpc("eva_warmup_review_hold", {
      p_observed_id: observedId,
      p_conversation_id: conversationId,
      p_message_id: messageId,
    });
    return !error && (data as { held?: unknown } | null)?.held === true;
  } catch {
    return false;
  }
}

/** Fila do LLM curto para os itens de revisar (sweep). Só sugere; nunca resolve. */
export async function classifyWarmupReviewQueue(
  client: Client,
  llm: LlmClassifier | null,
  limit = 20,
): Promise<{ classified: number }> {
  if (!llm) return { classified: 0 };
  const { data, error } = await client.rpc("eva_warmup_review_claim", { p_limit: limit });
  if (error || !Array.isArray(data)) return { classified: 0 };
  let classified = 0;
  for (const item of data as Array<{ id?: string; text?: string | null }>) {
    if (!item.id || !item.text) continue;
    const verdict = await llm(item.text);
    const saved = await client.rpc("eva_warmup_review_suggest", {
      p_observed_id: item.id,
      p_verdict: verdict,
    });
    if (!saved.error) classified += 1;
  }
  return { classified };
}

/**
 * RPC fora do ar ou com erro: a entrada é cliente (segue o funil com IA), nunca aquecimento,
 * mesmo em chip do Automind. Perder um cliente é pior que responder a um robô.
 */
function unavailable(input: WarmupInboundInput): { decision: WarmupDecision; reason: string } {
  return input.direction === "out"
    ? { decision: "ignored", reason: "decide_unavailable" }
    : { decision: "customer", reason: "decide_unavailable" };
}

export async function observeWarmupInbound(
  client: Client,
  deviceId: string,
  phone: string,
): Promise<{ warmup: boolean; fromDeviceId?: string | null }> {
  try {
    const { data, error } = await client.rpc("eva_warmup_observe_inbound", {
      p_device_id: deviceId,
      p_phone: phone,
    });
    if (error) return { warmup: false };
    const receipt = data as { warmup?: unknown; fromDeviceId?: string | null } | null;
    return receipt?.warmup === true
      ? { warmup: true, fromDeviceId: receipt.fromDeviceId ?? null }
      : { warmup: false };
  } catch {
    return { warmup: false };
  }
}
