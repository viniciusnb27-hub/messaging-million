export type AgentConversationMessage = {
  role: string;
  content: string | null;
};

const TRANSCRIBED_AUDIO_PREFIX = /^\s*\[Áudio transcrito\]\s*/iu;

const AUDIO_UNTRANSCRIBED_LINE = /^\s*\[Áudio não transcrito\]\s*$/iu;

export function hasTranscribedAudio(history: AgentConversationMessage[]): boolean {
  return history.some((message) => TRANSCRIBED_AUDIO_PREFIX.test(message.content ?? ""));
}

/**
 * Keeps the durable audit marker in storage while presenting a normal customer
 * utterance to the LLM. Voice is an input modality, not a separate sales flow.
 */
export function normalizeAgentConversationHistory(
  history: AgentConversationMessage[],
): Array<{ role: "assistant" | "user"; content: string }> {
  return history
    .map((message) => ({
      role: message.role === "assistant" ? ("assistant" as const) : ("user" as const),
      content: (message.content ?? "")
        .replace(TRANSCRIBED_AUDIO_PREFIX, "")
        .replace(AUDIO_UNTRANSCRIBED_LINE, "")
        .trim(),
    }))
    .filter((message) => message.content.length > 0);
}

export const NATIVE_VOICE_SALES_CONTINUITY_PROMPT = `

CONTINUIDADE COMERCIAL EM TEXTO OU ÁUDIO:
- Uma fala transcrita é apenas uma mensagem normal do cliente. Nunca mencione transcrição, áudio processado ou marcadores técnicos e nunca devolva a fala como se fosse a resposta.
- Responda primeiro à pergunta ou objeção real do cliente usando somente as informações comerciais confirmadas neste prompt e no histórico.
- Preserve a oferta e o produto ativos na conversa. Não troque de produto nem reinicie o atendimento, salvo quando o cliente pedir explicitamente outro assunto.
- Depois de responder, faça uma única pergunta curta e orientada ao próximo passo do funil (qualificação, teste, cadastro, agendamento ou fechamento), respeitando o estágio atual.
- Não declare cadastro, teste, agendamento, pagamento ou venda concluídos sem a confirmação ou ferramenta exigida pelo fluxo.`;

/** Applies only when the current inbound message is audio and EVA will reply in voice. */
export const NATIVE_VOICE_REPLY_STYLE_PROMPT = `

ESTILO DA RESPOSTA FALADA:
- Duração máxima: formule a resposta para caber em cerca de 15 segundos — no máximo 35 palavras e 240 caracteres. Use uma frase objetiva e, se necessário, uma pergunta curta. Não transforme a resposta em lista, não repita toda a oferta e não acrescente detalhes que o cliente não pediu.
- Estruture a fala em uma sequência simples: responda a intenção atual, apresente só o benefício ou informação necessária e convide para um único próximo passo. Quando a pergunta tiver resposta objetiva, comece por ela.`;
