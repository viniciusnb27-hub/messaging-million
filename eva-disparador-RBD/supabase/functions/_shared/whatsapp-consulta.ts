// Consulta pelo WhatsApp (frente C2). O cliente pede a consulta no chat e recebe o link da vídeo
// pelo mesmo caminho do portal. Aqui só moram as partes puras: reconhecer o pedido e escrever a
// resposta de cada cobertura. A decisão de cobertura e o reenvio vêm do banco
// (eva_whatsapp_consulta_cobertura / _reenviar); o link continua saindo de
// issueWhatsAppVideoSession. Sem banco, sem rede, sem Deno.

/** pedir = pronto atendimento por vídeo agora; especialista = consulta agendada e paga; reenviar = link de novo. */
export type ConsultaIntent = "pedir" | "especialista" | "reenviar" | null;

export type ConsultaDecision =
  | "COBERTA"
  | "DEGUSTACAO"
  | "PAGA"
  | "HUMANO"
  | "REGULARIZAR"
  | "CANCELADO"
  | "SEM_CADASTRO"
  | "DESLIGADO";

export type ConsultaCobertura = {
  decision: ConsultaDecision;
  paidEnabled?: boolean;
  nonSubscriberCents?: number;
  subscriberCents?: number;
};

const norm = (text: string) => text.normalize("NFD").replace(/[̀-ͯ]/g, "").toLowerCase();

const RESEND_RE =
  /\b(reenvi\w*|manda\w* (de novo|novamente|outra vez)|envia\w* (de novo|novamente|outra vez)|nao (recebi|chegou|abre|abriu)|perdi o link|link (de novo|novamente|nao abre))\b/;
const ASK_RE =
  /\b(quero|queria|preciso|gostaria|posso|como (faco|marco|agendo)|marcar|agendar|fazer|iniciar|abrir)\b.{0,40}\b(consulta|atendimento medico|medico|videochamada|video chamada|telemedicina)\b|\b(consulta|medico|videochamada)\b.{0,20}\b(agora|hoje|urgente)\b/;

const ASK_VERB_RE = /\b(quero|queria|preciso|gostaria|procuro)\b/;
const SPECIALIST_RE =
  /\b(especialista|agendar|agendamento|marcar|psicolog\w*|nutri\w*|dermato\w*|cardio\w*|ortoped\w*|ginecolog\w*|pediatr\w*|oftalmo\w*|neurolog\w*|urolog\w*|endocrin\w*|psiquiatr\w*)\b/;

/** Reconhece o pedido de consulta ou de reenvio do link. CPF e PIN já foram tratados antes. */
export function detectConsultaIntent(message: string | null | undefined): ConsultaIntent {
  if (!message || message.length > 300) return null;
  const text = norm(message);
  if (RESEND_RE.test(text) && /\b(link|video|consulta|chamada|acesso)\b/.test(text))
    return "reenviar";
  if (
    !ASK_RE.test(text) &&
    !/\b(agendar|marcar|especialista)\b/.test(text) &&
    !(ASK_VERB_RE.test(text) && SPECIALIST_RE.test(text))
  )
    return null;
  return SPECIALIST_RE.test(text) ? "especialista" : "pedir";
}

const DEP_ADD_RE =
  /\b(incluir|inclui|adicionar|adiciona|cadastrar|cadastra|acrescentar|inserir|colocar)\b.{0,40}\b(dependente|filh[oa]s?|espos[oa]|marido|mulher|conjuge|mae|pai|familiar|neto|neta|irmao|irma)\b|\b(quero|preciso|gostaria)\b.{0,20}\bdependentes?\b/;
const RETORNO_RE =
  /\b(retorn(o|ar)|voltar (no|ao|a) medico)\b.{0,30}\b(consulta|medico|agendar|marcar|remarcar)\b|\b(consulta|marcar|agendar|remarcar)\b.{0,25}\bretorno\b/;

/** Pedido de incluir dependente no plano (pós-compra). Não captura "consulta para o meu filho". */
export function detectDependenteIntent(message: string | null | undefined): boolean {
  if (!message || message.length > 300) return false;
  return DEP_ADD_RE.test(norm(message));
}

/** Pedido de consulta de retorno: quem agenda é a LSX, a EVA só avisa. */
export function detectRetornoIntent(message: string | null | undefined): boolean {
  if (!message || message.length > 300) return false;
  return RETORNO_RE.test(norm(message));
}

export const RETORNO_COPY =
  "O retorno é marcado pela própria equipe médica da clínica. Assim que o horário for agendado, eu te aviso por aqui antes da consulta. Se preferir, responda ATENDENTE.";

const brl = (cents: number) => `R$ ${(cents / 100).toFixed(2).replace(".", ",")}`;

export type ConsultaReply = {
  /** Texto fixo para o cliente. */
  text: string;
  /** Depois do texto, o servidor segue para a conferência do CPF e o link da vídeo. */
  forceVideoLink: boolean;
};

/** Resposta determinística para cada cobertura. Nunca cita dado pessoal. */
export function consultaReplyFor(cobertura: ConsultaCobertura): ConsultaReply | null {
  switch (cobertura.decision) {
    case "COBERTA":
      return {
        text: "Claro! Sua consulta está coberta pelo seu plano. Vou liberar a videochamada com o médico.",
        forceVideoLink: true,
      };
    case "DEGUSTACAO":
      return {
        text: "Claro! Sua primeira consulta é grátis. Vou liberar a videochamada com o médico.",
        forceVideoLink: true,
      };
    case "PAGA": {
      const price = cobertura.nonSubscriberCents
        ? ` A consulta com especialista custa ${brl(cobertura.nonSubscriberCents)}${
            cobertura.subscriberCents
              ? ` (${brl(cobertura.subscriberCents)} para quem tem plano)`
              : ""
          }.`
        : "";
      return {
        text: `Sua primeira consulta grátis já foi usada.${price} Um atendente vai te ajudar com o pagamento e a escolha do plano.`,
        forceVideoLink: false,
      };
    }
    case "HUMANO":
      return {
        text: "Para empresas com 5 ou mais vidas, um consultor vai falar com você em instantes.",
        forceVideoLink: false,
      };
    case "REGULARIZAR":
      return {
        text: "Seu plano tem uma pendência de pagamento. Assim que for regularizada eu libero a consulta. Quer que um atendente te ajude com isso?",
        forceVideoLink: false,
      };
    case "CANCELADO":
      return {
        text: "Seu plano está cancelado, por isso não consigo liberar a consulta por aqui. Um atendente pode te ajudar a reativar.",
        forceVideoLink: false,
      };
    // SEM_CADASTRO: segue o fluxo de cadastro existente (link do portal ou frente C1), sem texto novo.
    default:
      return null;
  }
}

export const CONSULTA_RESEND_COPY = {
  active: "Aqui está o seu link da videochamada de novo:",
  none: 'Não encontrei uma consulta aberta. Me diga "quero uma consulta" que eu libero uma nova.',
  expired: 'O link anterior expirou. Me diga "quero uma consulta" para eu conferir de novo.',
  limit: "Já reenviei o link algumas vezes. Um atendente vai te ajudar para não perder a consulta.",
} as const;

/** Texto do lembrete enviado uma vez, algum tempo depois do link. */
export function consultaReminderText(sessionUrl: string): string {
  return `Passando para lembrar: sua consulta por vídeo está liberada.\n${sessionUrl}\nSe precisar de ajuda, é só responder aqui.`;
}

/**
 * Resolve a resposta do pedido de consulta ou de reenvio. Devolve null quando nada deve mudar
 * (flag desligada, sem cadastro, erro do banco): quem chama segue o fluxo normal. Nunca lança.
 */
export async function resolveConsultaReply(
  service: { rpc: (name: string, args: Record<string, unknown>) => PromiseLike<unknown> },
  conversationId: string,
  intent: Exclude<ConsultaIntent, null>,
): Promise<{ text: string; forceVideoLink: boolean; decision: string } | null> {
  try {
    if (intent === "reenviar") {
      const res = (await service.rpc("eva_whatsapp_consulta_reenviar", {
        p_conversation_id: conversationId,
      })) as
        | { data?: { outcome?: string; sessionUrl?: string } | null; error?: unknown }
        | undefined;
      const r = res?.error ? null : res?.data;
      if (!r) return null;
      const text =
        r.outcome === "ACTIVE" && typeof r.sessionUrl === "string"
          ? `${CONSULTA_RESEND_COPY.active}\n${r.sessionUrl}`
          : r.outcome === "NENHUMA"
            ? CONSULTA_RESEND_COPY.none
            : r.outcome === "EXPIRADA"
              ? CONSULTA_RESEND_COPY.expired
              : r.outcome === "LIMITE"
                ? CONSULTA_RESEND_COPY.limit
                : null;
      return text ? { text, forceVideoLink: false, decision: `REENVIO_${r.outcome}` } : null;
    }
    const res = (await service.rpc("eva_whatsapp_consulta_cobertura", {
      p_conversation_id: conversationId,
    })) as { data?: ConsultaCobertura | null; error?: unknown } | undefined;
    if (res?.error || !res?.data) return null;
    const reply = consultaReplyFor(res.data);
    return reply ? { ...reply, decision: res.data.decision } : null;
  } catch {
    return null;
  }
}
