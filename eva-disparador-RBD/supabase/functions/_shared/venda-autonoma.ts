// Escala S3: a Eva vende sozinha para MEI, pessoa física e empresa pequena (flag
// eva.venda_autonoma_mei, OFF).
//
// Camada sobre o roteador determinístico do receptivo (receptive-sales-turn + ad-lead-script).
// O roteador continua decidindo o que muda o rumo (emergência, pessoa, pronto atendimento,
// CPF, conta grande = consultor). Aqui entra só o roteiro curto de venda:
//   abertura (dor, benefício, 1ª consulta grátis) -> para quem e quantas pessoas ->
//   preço da tabela oficial -> link do portal -> (portal: cadastro, consulta grátis, paga) ->
//   retomada (sumiu e voltou, cobrança aberta, já fez a consulta grátis).
//
// Alinhamento 27/10 (decisão do dono): com a flag eva.whatsapp_cadastro_chat ligada (input.chat)
// a venda é 100% pelo WhatsApp. No lugar do portal entram os passos da C1/C2 (#955/#960), que
// o process-message já executa quando a Eva emite OPEN_EVA_PATIENT_REGISTRATION: cadastro com
// CPF, dependentes com CPF e celular, PIN criado pelo próprio paciente, PIX no chat e link da
// vídeo. Esta camada não reimplementa nada disso: só escolhe os textos e o marcador. Pelo
// WhatsApp cadastrado a C1 não pede OTP. O portal continua como alternativa (flag desligada
// ou chat indisponível = link do portal, como antes).
// Respostas que não dependem do texto livre do cliente saem prontas, sem IA. Preço só da lista
// oficial do banco (planos) e da tabela única de consulta; sem lista, sem preço.
// Função pura: sem banco, sem rede, sem Deno.

import type { AdLeadTurnPlan } from "./ad-lead-script.ts";
import { parseCustomerKind } from "./eden-v2.ts";
import { isVendaOfferAcceptance } from "./receptive-sales-turn.ts";
import {
  detectObjection,
  formatBRL,
  objectionPromptBlock,
  type OfficialPlan,
  renderPriceTemplate,
  simulatePrice,
  TEMPLATE_LINK,
} from "./sales-n2.ts";

/** Lido por public.eva_venda_autonoma_context (null = flag desligada). */
export type VendaAutonomaContext = {
  enabled: boolean;
  client_status: string | null;
  trial_used: boolean;
  portal_link_sent: boolean;
  pending_payment: boolean;
  hours_since_previous_user: number | null;
  consultation_prices: readonly {
    rule: string;
    label: string;
    nonSubscriberCents: number;
    subscriberCents: number;
  }[];
};

export type VendaAutonomaStage =
  | "off"
  | "ad_lead"
  | "router"
  | "client"
  | "link"
  | "pending_payment"
  | "plan_offer"
  | "comeback"
  | "opening"
  | "price"
  | "objection"
  | "script"
  | "b2b_opening"
  | "b2b_price"
  | "b2b_nr1"
  | "b2b_script";

export type VendaAutonomaTurnInput = {
  message: string | null | undefined;
  /** Última resposta da Eva antes desta mensagem. */
  previousAssistant?: string | null;
  earlierUserMessages: readonly (string | null | undefined)[];
  leadData: Record<string, unknown> | null | undefined;
  plans: OfficialPlan[] | null;
  contactFirstName?: string | null;
  incomingWasAudio?: boolean;
  /**
   * Cadastro e pagamento pelo chat (eva.whatsapp_cadastro_chat ligada e a C1 ativa nesta
   * conversa). Falso ou ausente = o link do portal, como antes.
   */
  chat?: boolean;
};

export type VendaAutonomaTurnPlan = {
  stage: VendaAutonomaStage;
  /** Plano do roteador, com o bloco do prompt e o marcador desta camada. */
  turn: AdLeadTurnPlan;
  /** Resposta pronta, sem IA (null = a IA escreve com o bloco). */
  templateReply: string | null;
  /** Qualificação lida nesta camada (gravada em lead_data junto com a do roteador). */
  leadFields?: {
    tipo_cliente?: "pf";
    vidas?: string;
  };
};

// Resposta à pergunta de abertura "é só para você ou também para sua família?".
const ASKED_WHO = /\bso (para|pra) (voce|vc)\b.*\bfamilia\b|\bpara quantas pessoas\b/;
const ONLY_ME =
  /^(e |eh )?(so |somente |apenas )?(para |pra )?(mim|eu)( mesmo| mesma| sozinh[oa])?( so| mesmo)?[ ,!.]*$|^(so|somente|apenas) eu\b|^sozinh[oa]\b|^(e )?individual\b/;
const FAMILY_NO_NUMBER =
  /^(e |eh )?(tambem |pra |para |com )?(a |minha )?familia\b|\b(eu e (minha|meu)|com (minha|meu|a) familia)\b/;

export const TEMPLATE_ASK_FAMILY_SIZE =
  "Ótimo! Quantas pessoas seriam no total, contando com você?";

/** Hora sem falar a partir da qual a volta do cliente é tratada como retomada. */
export const COMEBACK_HOURS = 12;

const MARKER = "OPEN_EVA_PATIENT_REGISTRATION";

// Rumos do roteador que ganham do roteiro (segurança, pessoa, atendimento, consultor, CPF).
const ROUTER_FIRST = new Set<string>([
  "emergency",
  "human",
  "care_cpf",
  "care_now",
  "no_registration",
  "large_account",
  "cpf_unsolicited",
]);

/** Já é cliente (ou cancelou): não recebe oferta de consulta grátis nem de plano. */
const CLIENT_STATUSES = new Set([
  "PAGANTE",
  "DEPENDENTE",
  "CORTESIA",
  "INADIMPLENTE",
  "SUSPENSO",
  "CANCELADO",
]);

const normalize = (value: string | null | undefined) =>
  String(value ?? "")
    .replace(/^\s*\[Áudio transcrito\]\s*/iu, "")
    .toLowerCase()
    .normalize("NFD")
    .replace(/[̀-ͯ]/g, "")
    .replace(/\s+/g, " ")
    .trim();

const SHORT_HELLO =
  /^(oi+|ola|opa|eae|e ai|bom dia|boa tarde|boa noite|tudo bem|oi tudo bem|ola tudo bem|voltei|to aqui|estou aqui|sim|tenho interesse|tenho sim|me interessa|interessa|pode falar|pode)[ ,!.?]*(tudo bem|td bem|tudo bom|eva)?[ ,!.?]*$/;

/** Regras fixas do roteiro, acrescentadas a toda resposta escrita pela IA nesta camada. */
export const VENDA_AUTONOMA_RULES =
  "\n\nVENDA SEM VENDEDOR (pessoa física e MEI): você conduz a venda até o fim. Colete só o mínimo: para quem é (só a pessoa, família ou empresa) e quantas pessoas. Nunca peça CPF, nome, e-mail, endereço ou dados de pagamento pelo WhatsApp: o cadastro e o pagamento são feitos pela própria pessoa no portal. Nunca escreva o endereço do portal: quando a pessoa aceitar, emita OPEN_EVA_PATIENT_REGISTRATION em uma linha isolada. Nunca ofereça desconto, condição especial ou prazo que não esteja neste prompt. Termine sempre com uma única pergunta que leve ao próximo passo.";

/** Fatos de preço da tabela única de consulta, quando o banco tem a tabela. */
export function consultationPriceFacts(ctx: VendaAutonomaContext | null): string {
  const rows = (ctx?.consultation_prices ?? []).filter(
    (r) =>
      r &&
      typeof r.label === "string" &&
      Number.isSafeInteger(r.nonSubscriberCents) &&
      Number.isSafeInteger(r.subscriberCents) &&
      r.nonSubscriberCents > 0 &&
      r.subscriberCents > 0,
  );
  if (!rows.length) return "";
  const parts = rows.map(
    (r) =>
      `${r.label}: ${formatBRL(r.nonSubscriberCents)} avulsa, ${formatBRL(r.subscriberCents)} para assinante`,
  );
  return ` Tabela única de consultas agendadas (use exatamente): ${parts.join("; ")}. A primeira consulta é grátis na degustação.`;
}

function individualLine(plans: OfficialPlan[] | null): string {
  const sim = simulatePrice("pf", 1, plans);
  return sim.status === "plan"
    ? ` O plano ${sim.label} custa ${formatBRL(sim.amountCents)} por mês, sem taxa de adesão.`
    : "";
}

/**
 * As mesmas regras com a venda 100% pelo WhatsApp: o cadastro (CPF, dependentes, PIN criado
 * pelo próprio paciente) e o PIX acontecem aqui, em passos fixos do sistema (C1/C2); a IA só
 * convida e responde dúvidas.
 */
export const VENDA_AUTONOMA_CHAT_RULES =
  "\n\nVENDA SEM VENDEDOR (pessoa física e MEI), TUDO PELO WHATSAPP: você conduz a venda até o fim, aqui mesmo. Colete só o mínimo: para quem é (só a pessoa, família ou empresa) e quantas pessoas. O cadastro (CPF, dependentes e a criação do PIN pela própria pessoa) e o pagamento por PIX acontecem aqui no chat, em passos fixos conduzidos pelo sistema. Você nunca pede nem repete CPF, PIN, data de nascimento ou dados de pagamento por conta própria e nunca diz que já cadastrou ou que o pagamento caiu. Não mande link nem fale do portal como caminho principal: o portal é só uma alternativa se a pessoa preferir. Quando a pessoa aceitar, emita OPEN_EVA_PATIENT_REGISTRATION em uma linha isolada. Nunca ofereça desconto, condição especial ou prazo que não esteja neste prompt. Termine sempre com uma única pergunta que leve ao próximo passo.";

const withRules = (turn: AdLeadTurnPlan, block: string, chat?: boolean): AdLeadTurnPlan => ({
  ...turn,
  promptBlock: `${block}${chat ? VENDA_AUTONOMA_CHAT_RULES : VENDA_AUTONOMA_RULES}`,
});

const greet = (name: string | null | undefined) => {
  const first = String(name ?? "")
    .trim()
    .split(/\s+/)[0];
  return first && !/\d|@/.test(first) ? `Oi, ${first}!` : "Oi!";
};

export const TEMPLATE_OPENING = (name?: string | null) =>
  `${greet(name)} Aqui é a Eva, da MobiMedical. Quem trabalha por conta própria não pode perder o dia numa fila: com a gente você fala com um médico por vídeo em poucos minutos, 24 horas, pelo celular. A primeira consulta é grátis. É só para você ou também para sua família?`;

export const TEMPLATE_PENDING_PAYMENT_CHAT =
  "Vi que o seu pagamento ainda está em aberto. Quer que eu gere o PIX aqui no chat para você concluir?";

export const TEMPLATE_COMEBACK_LINK =
  "Que bom que você voltou! O link anterior já expirou por segurança. Quer que eu te mande um novo link do portal para fazer sua primeira consulta grátis?";

export const TEMPLATE_COMEBACK =
  "Que bom que você voltou! A primeira consulta com médico por vídeo continua grátis. É só para você ou também para sua família?";

export const TEMPLATE_PENDING_PAYMENT =
  "Vi que o seu pagamento ainda está em aberto no portal, na aba Financeiro. Quer que eu te mande o link do portal para concluir?";

export function templatePlanOffer(plans: OfficialPlan[] | null, chat?: boolean): string | null {
  const sim = simulatePrice("pf", 1, plans);
  if (sim.status !== "plan") return null;
  const close = chat
    ? "Quer assinar agora, por aqui mesmo? Eu cuido do cadastro e do PIX."
    : "Quer que eu te mande o link do portal para assinar?";
  return `Que bom falar com você de novo! Para continuar com médico 24 horas pelo celular, o plano ${sim.label} custa ${formatBRL(sim.amountCents)} por mês, sem taxa de adesão. ${close}`;
}

/**
 * Frase que acompanha o link do portal. Quem já fez a consulta grátis ou já começou a pagar não
 * recebe a promessa de "primeira consulta grátis" de novo. null = texto padrão do sistema.
 */
export function portalLinkLead(ctx: VendaAutonomaContext | null): string | null {
  if (!ctx?.enabled) return null;
  if (ctx.pending_payment)
    return "Pelo link abaixo você entra no portal e conclui o pagamento do seu plano na aba Financeiro:";
  if (ctx.trial_used || ctx.client_status === "OPORTUNIDADE")
    return "Pelo link abaixo você entra no portal e escolhe o seu plano na aba Financeiro:";
  return null;
}

/**
 * Decide o roteiro desta resposta. Sem contexto (flag desligada) devolve o plano do roteador
 * sem nenhuma mudança.
 */
export function planVendaAutonomaTurn(
  base: AdLeadTurnPlan,
  input: VendaAutonomaTurnInput,
  ctx: VendaAutonomaContext | null,
): VendaAutonomaTurnPlan {
  if (!ctx?.enabled) return { stage: "off", turn: base, templateReply: null };
  // Lead de anúncio: o roteiro próprio (eva.ad_lead_approach) continua mandando.
  if (base.adLeadStage) return { stage: "ad_lead", turn: base, templateReply: null };
  if (ROUTER_FIRST.has(base.intent)) return { stage: "router", turn: base, templateReply: null };

  const chat = Boolean(input.chat);
  const message = normalize(input.message);
  const earlier = input.earlierUserMessages.filter((m) => normalize(m)).length;
  const shortHello = SHORT_HELLO.test(message);
  const template = (stage: VendaAutonomaStage, reply: string | null, block: string) =>
    reply && !input.incomingWasAudio
      ? { stage, turn: { ...base, forcedMarker: null }, templateReply: reply }
      : { stage, turn: withRules(base, block, chat), templateReply: null };

  if (CLIENT_STATUSES.has(ctx.client_status ?? "")) {
    return {
      stage: "client",
      turn: {
        ...base,
        forcedMarker: null,
        promptBlock: chat
          ? '\n\nJÁ É CLIENTE: não ofereça consulta grátis nem plano. Responda o que a pessoa perguntou em até duas frases; se ela precisar de médico, diga que é só pedir aqui, escrevendo "quero consulta", que o link da vídeo vem pelo chat.'
          : "\n\nJÁ É CLIENTE: não ofereça consulta grátis nem plano. Responda o que a pessoa perguntou em até duas frases; se ela precisar de médico, diga que pelo portal ela inicia o atendimento ou que pode pedir aqui o pronto atendimento.",
      },
      templateReply: null,
    };
  }

  // Quer contratar ou aceitou o convite: resposta pronta + marcador. O sistema troca o marcador
  // pelo primeiro passo do cadastro no chat (C1) ou, sem chat, pelo link do portal.
  if (base.intent === "buy_now" || isVendaOfferAcceptance(input.message, input.previousAssistant)) {
    return {
      stage: "link",
      turn: { ...base, forcedMarker: MARKER },
      templateReply: `${TEMPLATE_LINK}\n${MARKER}`,
    };
  }

  // Empresa (CNPJ, funcionários, colaboradores; nunca MEI): roteiro B2B próprio.
  const segment = parseCustomerKind(
    base.leadFields.tipo_cliente ?? input.leadData?.tipo_cliente ?? null,
  );
  if (segment === "empresa") return planB2bTurn(base, input, ctx, message);

  // "Só para mim" ou "família" logo depois da pergunta de abertura: qualificação sem IA.
  const askedWho = ASKED_WHO.test(normalize(input.previousAssistant));
  if (askedWho && base.intent !== "sizing" && ONLY_ME.test(message)) {
    const reply = renderPriceTemplate(simulatePrice("pf", 1, input.plans), input.plans, { chat });
    return {
      ...template(
        "price",
        reply,
        `\n\nPREÇO: é só para a pessoa. Diga o preço do plano Individual deste prompt em uma frase, lembre que a primeira consulta é grátis e pergunte ${chat ? "se pode fazer o cadastro agora, por aqui mesmo" : "se pode mandar o link do portal"}.`,
      ),
      leadFields: { tipo_cliente: "pf", vidas: "1" },
    };
  }
  if (askedWho && base.intent === "other" && FAMILY_NO_NUMBER.test(message)) {
    return template(
      "price",
      TEMPLATE_ASK_FAMILY_SIZE,
      "\n\nFAMÍLIA: pergunte só quantas pessoas seriam no total, contando com a pessoa.",
    );
  }

  const priceFacts = consultationPriceFacts(ctx);
  const closing = chat
    ? "se pode fazer o cadastro agora, por aqui mesmo"
    : "se pode mandar o link do portal";
  const objection = base.intent === "objection" ? detectObjection(input.message) : null;

  if (objection || base.intent === "objection") {
    const block = objection
      ? objectionPromptBlock(objection)
      : "\n\nOBJEÇÃO: responda em até duas frases curtas, com empatia e só com fatos deste prompt.";
    return {
      stage: "objection",
      turn: withRules(
        base,
        `${block}${individualLine(input.plans)}${priceFacts} Termine perguntando ${closing} para a primeira consulta grátis.`,
        chat,
      ),
      templateReply: null,
    };
  }

  // Preço e tamanho do plano: tabela oficial, sem IA.
  if (base.intent === "price" || base.intent === "sizing") {
    const kind = String(input.leadData?.tipo_cliente ?? "");
    const livesRaw = String(input.leadData?.vidas ?? "").match(/\d{1,5}/)?.[0];
    const sim = simulatePrice(kind, livesRaw ? Number(livesRaw) : null, input.plans);
    const reply = sim.status === "human" ? null : renderPriceTemplate(sim, input.plans, { chat });
    return template(
      "price",
      reply,
      `\n\nPREÇO: responda com o preço em uma frase, só com os planos deste prompt.${priceFacts} Lembre que a primeira consulta é grátis e pergunte ${closing}.`,
    );
  }

  if (
    ctx.pending_payment &&
    (shortHello || base.intent === "greeting" || base.intent === "other")
  ) {
    const pendingReply = chat ? TEMPLATE_PENDING_PAYMENT_CHAT : TEMPLATE_PENDING_PAYMENT;
    return template(
      "pending_payment",
      shortHello || base.intent === "greeting" ? pendingReply : null,
      chat
        ? "\n\nCOBRANÇA ABERTA: a pessoa já começou a contratar e o pagamento está em aberto. Responda o que ela perguntou em até duas frases e ofereça gerar o PIX aqui no chat para concluir. Nunca diga que o pagamento caiu."
        : "\n\nCOBRANÇA ABERTA: a pessoa já começou a contratar e o pagamento está em aberto no portal, na aba Financeiro. Responda o que ela perguntou em até duas frases e ofereça mandar o link do portal para concluir. Nunca peça pagamento pelo WhatsApp.",
    );
  }

  if (ctx.trial_used || ctx.client_status === "OPORTUNIDADE") {
    return template(
      "plan_offer",
      shortHello || base.intent === "greeting" ? templatePlanOffer(input.plans, chat) : null,
      `\n\nJÁ FEZ A CONSULTA GRÁTIS: não ofereça outra consulta grátis. Responda o que ela perguntou e ofereça o plano (preço deste prompt; sem saber para quantas pessoas, use o Individual).${priceFacts} Termine perguntando ${chat ? "se pode fazer o cadastro e o PIX agora, por aqui mesmo" : "se pode mandar o link do portal para assinar"}.`,
    );
  }

  const comeback =
    earlier > 0 && (ctx.hours_since_previous_user ?? 0) >= COMEBACK_HOURS && shortHello;
  if (comeback) {
    return {
      stage: "comeback",
      turn: { ...base, forcedMarker: null },
      templateReply: input.incomingWasAudio
        ? null
        : ctx.portal_link_sent && !chat
          ? TEMPLATE_COMEBACK_LINK
          : TEMPLATE_COMEBACK,
    };
  }

  // Primeira resposta ao disparo: abertura curta para MEI e pessoa física.
  if (earlier === 0 && (base.intent === "greeting" || base.intent === "other")) {
    return template(
      "opening",
      shortHello || base.intent === "greeting" ? TEMPLATE_OPENING(input.contactFirstName) : null,
      `\n\nABERTURA (primeira resposta ao nosso contato): em até três frases curtas, responda o que a pessoa disse, mostre a dor (quem trabalha por conta própria não pode perder o dia numa fila) e o benefício (médico por vídeo em poucos minutos, 24 horas, pelo celular), diga que a primeira consulta é grátis${individualLine(input.plans)} e pergunte só para quem seria (só você ou também a família).`,
    );
  }

  return {
    stage: "script",
    turn: withRules(base, `${base.promptBlock}${priceFacts}`, chat),
    templateReply: null,
  };
}

// --- Roteiro B2B (empresa) ----------------------------------------------------------------
// Para você e seus colaboradores; argumento NR-1 (riscos psicossociais e saúde mental no
// trabalho); nunca plano familiar. De 1 a 4 vidas a empresa contrata sozinha no portal (tabela
// oficial "Empresa N vidas"); 5 vidas ou mais o roteador já passa para o consultor.
// Ficha Éden: o produto NR-1 ainda NÃO está à venda ("em breve"): sem preço, sem combo e sem
// dizer que o plano cumpre a NR-1. A NR-1 entra só como motivo para cuidar da saúde da equipe.

const NR1 = /\bnr ?-? ?1\b|\bnr1\b|riscos? psicossocia|saude mental|burnout/;

export const B2B_RULES =
  "\n\nEMPRESA (para você e seus colaboradores): nunca ofereça plano familiar, Individual ou Duplo; o plano é por vida (Empresa N vidas deste prompt). Argumento: com a NR-1, a empresa precisa cuidar dos riscos psicossociais e da saúde mental no trabalho, e médico por vídeo 24 horas para a equipe ajuda a cuidar de quem trabalha com você. O serviço de NR-1 da MobiMedical chega em breve: não informe preço, não monte combo e nunca diga que o plano cumpre a NR-1. De 1 a 4 vidas a empresa contrata sozinha pelo link do portal; com 5 vidas ou mais um consultor monta o plano (emita TRANSFER_LEAD).";

export const B2B_CHAT_RULES =
  "\n\nA empresa pequena também compra pelo WhatsApp: o cadastro do responsável e o PIX acontecem aqui, em passos fixos do sistema; nunca peça nem repita CPF, CNPJ ou PIN por conta própria. Não mande link do portal como caminho principal.";

export const TEMPLATE_B2B_OPENING = (name?: string | null) =>
  `${greet(name)} Aqui é a Eva, da MobiMedical. Para empresas, somos o benefício de saúde para você e seus colaboradores: médico por vídeo 24 horas, sem ninguém perder o dia de trabalho. Com a NR-1, cuidar da saúde, inclusive a mental, de quem trabalha com você ficou ainda mais importante. Quantas pessoas teriam o benefício, contando com você?`;

export const TEMPLATE_B2B_NR1 =
  "A NR-1 pede que a empresa cuide dos riscos psicossociais, como estresse e saúde mental no trabalho. O serviço de NR-1 da MobiMedical chega em breve. Hoje você já pode dar médico 24 horas por vídeo para você e sua equipe. Quantas pessoas teriam o benefício?";

export function templateB2bPrice(plans: OfficialPlan[] | null): string | null {
  const sim = simulatePrice("empresa", 1, plans);
  if (sim.status !== "plan") return null;
  return `Para empresa, o plano custa ${formatBRL(sim.amountCents)} por vida por mês, para você e seus colaboradores, sem taxa de adesão. A primeira consulta é grátis. Quantas pessoas teriam o benefício, contando com você?`;
}

function planB2bTurn(
  base: AdLeadTurnPlan,
  input: VendaAutonomaTurnInput,
  ctx: VendaAutonomaContext,
  message: string,
): VendaAutonomaTurnPlan {
  const chat = Boolean(input.chat);
  const earlier = input.earlierUserMessages.filter((m) => normalize(m)).length;
  const audio = Boolean(input.incomingWasAudio);
  const ready = (stage: VendaAutonomaStage, reply: string | null, block: string) =>
    reply && !audio
      ? { stage, turn: { ...base, forcedMarker: null }, templateReply: reply }
      : {
          stage,
          turn: withRules(base, `${block}${B2B_RULES}${chat ? B2B_CHAT_RULES : ""}`),
          templateReply: null,
        };

  if (ctx.pending_payment && SHORT_HELLO.test(message)) {
    return ready(
      "pending_payment",
      chat ? TEMPLATE_PENDING_PAYMENT_CHAT : TEMPLATE_PENDING_PAYMENT,
      "",
    );
  }
  if (NR1.test(message)) {
    return ready(
      "b2b_nr1",
      TEMPLATE_B2B_NR1,
      "\n\nNR-1: a pessoa perguntou da NR-1. Explique em uma frase, diga que o serviço chega em breve e volte para o benefício de saúde da equipe.",
    );
  }

  const livesRaw =
    base.leadFields.vidas ?? String(input.leadData?.vidas ?? "").match(/\d{1,5}/)?.[0];
  const lives = livesRaw ? Number(livesRaw) : null;
  if (base.intent === "sizing" || base.intent === "price" || lives !== null) {
    const sim = simulatePrice("empresa", lives, input.plans);
    const reply =
      sim.status === "plan"
        ? renderPriceTemplate(sim, input.plans, { chat })
        : lives === null
          ? templateB2bPrice(input.plans)
          : null;
    if (base.intent === "sizing" || base.intent === "price")
      return ready(
        "b2b_price",
        reply,
        "\n\nPREÇO EMPRESA: diga o preço por vida da tabela oficial em uma frase e pergunte quantas pessoas teriam o benefício ou se pode mandar o link do portal.",
      );
  }

  if (base.intent === "objection") {
    const kind = detectObjection(input.message);
    return {
      stage: "objection",
      turn: withRules(
        base,
        `${kind ? objectionPromptBlock(kind) : "\n\nOBJEÇÃO: responda em até duas frases curtas, com empatia."}${B2B_RULES}${consultationPriceFacts(ctx)} Termine perguntando se pode mandar o link do portal.`,
      ),
      templateReply: null,
    };
  }

  if (earlier <= 1 && lives === null && (base.intent === "other" || base.intent === "greeting")) {
    return ready(
      "b2b_opening",
      SHORT_COMPANY.test(message) ? TEMPLATE_B2B_OPENING(input.contactFirstName) : null,
      "\n\nABERTURA EMPRESA: em até três frases, apresente a MobiMedical como benefício para a pessoa e os colaboradores, use o argumento da NR-1 e pergunte quantas pessoas teriam o benefício.",
    );
  }

  return {
    stage: "b2b_script",
    turn: withRules(base, `${base.promptBlock}${B2B_RULES}`),
    templateReply: null,
  };
}

// "tenho uma empresa", "é para minha empresa", "sou empresário": cabe a abertura pronta.
const SHORT_COMPANY =
  /^(e |eh )?(sim,? )?(tenho (uma )?empresa|(e |eh )?(pra|para) (a |minha )?empresa|sou (empresari[oa]|dono|dona)( de (uma )?empresa)?|minha empresa|empresa|pj|cnpj)[ ,!.?]*$/;
