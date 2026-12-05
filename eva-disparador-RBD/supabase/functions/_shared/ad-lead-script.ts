import {
  planReceptiveTurn,
  type ReceptiveTurnFlags,
  type ReceptiveTurnInput,
  type ReceptiveTurnPlan,
} from "./receptive-sales-turn.ts";

// Roteiro curto do lead de anúncio ou landing page (flag eva.ad_lead_approach). A primeira
// mensagem já saiu por template (motor de follow-up, toque ad_lead_opener); aqui cada resposta
// do cliente segue o mesmo funil determinístico do SPIN, com quatro passos:
// confirma o interesse -> oferece a degustação (1 consulta grátis) -> manda o link do portal ->
// depois da primeira consulta, oferece o plano. Função pura: sem banco, sem rede, sem Deno.

/** Lido por public.eva_ad_lead_context (null quando a flag está desligada). */
export type AdLeadContext = {
  source: string;
  campaign: string;
  offer: string;
  variant: number | null;
  status: string;
  client_status: string | null;
  trial_used: boolean;
};

export type AdLeadStage = "client" | "confirm_interest" | "offer_trial" | "plan_offer";

export type AdLeadTurnPlan = ReceptiveTurnPlan & { adLeadStage: AdLeadStage | null };

// Rumos do SPIN que valem para qualquer lead e ganham do roteiro: sintoma grave, pedido de
// pessoa, pronto atendimento, CPF, conta grande e quem já quer o link.
const SPIN_FIRST = new Set<ReceptiveTurnPlan["intent"]>([
  "emergency",
  "human",
  "care_cpf",
  "care_now",
  "no_registration",
  "large_account",
  "buy_now",
  "cpf_unsolicited",
]);

/** Quem já é cliente (status da fonte única) não recebe oferta de degustação nem de plano. */
const CLIENT_STATUSES = new Set(["PAGANTE", "DEPENDENTE", "CORTESIA", "INADIMPLENTE", "SUSPENSO"]);

const clean = (value: string) => value.replace(/["\n]/g, " ").trim().slice(0, 80);

export function planAdLeadTurn(
  input: ReceptiveTurnInput,
  flags: ReceptiveTurnFlags,
  ctx: AdLeadContext | null,
): AdLeadTurnPlan {
  const base = planReceptiveTurn(input, {
    ...flags,
    acceptOfferWithoutQuestion: ctx?.status === "PENDING",
  });
  if (!ctx || ctx.status !== "PENDING") return { ...base, adLeadStage: null };
  if (SPIN_FIRST.has(base.intent)) {
    return { ...base, adLeadStage: CLIENT_STATUSES.has(ctx.client_status ?? "") ? "client" : null };
  }

  const origin = `LEAD DE ANÚNCIO: a pessoa veio de "${clean(ctx.campaign)}" e pediu "${clean(ctx.offer)}". Ela não puxou a conversa; a primeira mensagem foi nossa.`;

  if (CLIENT_STATUSES.has(ctx.client_status ?? "") || ctx.client_status === "CANCELADO") {
    return {
      ...base,
      adLeadStage: "client",
      promptBlock: `\n\n${origin} Ela já é cliente. Não ofereça consulta grátis nem plano. Responda o que ela perguntou em até duas frases e, se precisar de médico, diga que pelo portal ela inicia o atendimento.`,
      forcedMarker: null,
    };
  }

  // OPORTUNIDADE: degustação ou cortesia que acabou sem pagamento; já usou a consulta grátis.
  if (ctx.trial_used || ctx.client_status === "OPORTUNIDADE") {
    return {
      ...base,
      adLeadStage: "plan_offer",
      promptBlock: `\n\n${origin} Ela já fez a primeira consulta grátis. Em até duas frases, pergunte como foi e ofereça o plano (preço deste prompt; se não sabe para quantas pessoas, use o Individual). Termine perguntando se pode mandar o link do portal para assinar.`,
      forcedMarker: null,
    };
  }

  const earlier = input.earlierUserMessages.filter((m) => String(m ?? "").trim()).length;
  if (earlier === 0 && (base.intent === "greeting" || base.intent === "other")) {
    return {
      ...base,
      intent: "other",
      adLeadStage: "confirm_interest",
      promptBlock: `\n\n${origin} Esta é a primeira resposta dela. Não se apresente de novo e não faça perguntas de qualificação. Em até duas frases, confirme que ela ainda quer a consulta, explique que a primeira consulta é grátis, por vídeo e sem compromisso, e termine perguntando se pode mandar o link do portal.`,
    };
  }

  return {
    ...base,
    adLeadStage: "offer_trial",
    promptBlock: `${base.promptBlock}\n\n${origin} Não faça o questionário completo de qualificação: responda em até duas frases e termine sempre convidando para a primeira consulta grátis pelo link do portal.`,
  };
}
