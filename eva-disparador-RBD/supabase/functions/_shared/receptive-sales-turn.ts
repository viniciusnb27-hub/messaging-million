import { decideSalesRoute } from "./eden-v2.ts";

// Roteamento determinístico de cada mensagem do agente receptivo de venda
// (SPIN da MobiMedical). O modelo continua escrevendo a resposta, mas o que
// muda o rumo da conversa (pronto atendimento, CPF pedido pelo sistema, conta
// grande para o consultor, link do portal para quem quer comprar) é decidido
// aqui, a partir do texto do cliente, e não depende de o modelo lembrar.
// Função pura: sem banco, sem rede, sem Deno.

/** Texto fixo com que o servidor pede o CPF antes de liberar o pronto atendimento. */
export const PRONTO_CPF_REQUEST_COPY =
  "Para liberar o pronto atendimento com segurança, confirme o CPF cadastrado enviando os 11 dígitos nesta conversa. Não envie senha ou código de acesso.";

export type ReceptiveTurnIntent =
  | "emergency"
  | "human"
  | "care_cpf"
  | "care_now"
  | "no_registration"
  | "large_account"
  | "buy_now"
  | "cpf_unsolicited"
  | "sizing"
  | "objection"
  | "price"
  | "greeting"
  | "other";

export type ReceptiveForcedMarker =
  | "SEND_MAGIC_LINK"
  | "OPEN_EVA_PATIENT_REGISTRATION"
  | "TRANSFER_LEAD"
  | null;

export type ReceptiveTurnInput = {
  /** Mensagem atual do cliente (texto ou áudio transcrito). */
  message: string | null | undefined;
  /** Última resposta da Eva antes desta mensagem. */
  previousAssistant: string | null | undefined;
  /** Mensagens anteriores do cliente, da mais antiga para a mais nova, sem a atual. */
  earlierUserMessages: readonly (string | null | undefined)[];
  /** A mensagem atual traz um número com formato de CPF. */
  messageHasCpf: boolean;
};

export type ReceptiveTurnFlags = {
  /** agent_clinic_config.enabled: o link assinado do portal está disponível. */
  clinicEnabled: boolean;
  prontoEnabled: boolean;
  magicLinkEnabled: boolean;
  /** Lead de anúncio: o convite sem pergunta ("responda quero") também vale como oferta. */
  acceptOfferWithoutQuestion?: boolean;
};

export type ReceptiveTurnPlan = {
  intent: ReceptiveTurnIntent;
  /** Bloco acrescentado ao prompt de sistema desta resposta. */
  promptBlock: string;
  /** Marcador que o servidor garante nesta resposta, mesmo que o modelo esqueça. */
  forcedMarker: ReceptiveForcedMarker;
  /** Dados de qualificação lidos da conversa (gravados em lead_data). */
  leadFields: { tipo_cliente?: "empresa" | "mei" | "pf"; vidas?: string };
  transferReason: string | null;
};

export const RECEPTIVE_STYLE_BLOCK =
  "\n\nESTILO DESTA RESPOSTA (WhatsApp): no máximo 3 frases curtas. Faça uma única pergunta. Termine sempre com o próximo passo: uma pergunta de qualificação ou o convite para a primeira consulta grátis pelo link do portal.";

const normalize = (value: string | null | undefined) =>
  String(value ?? "")
    .replace(/^\s*\[Áudio transcrito\]\s*/iu, "")
    .toLowerCase()
    .normalize("NFD")
    .replace(/[̀-ͯ]/g, "")
    .replace(/\s+/g, " ")
    .trim();

const NUMBER_WORDS: Record<string, number> = {
  um: 1,
  uma: 1,
  dois: 2,
  duas: 2,
  tres: 3,
  quatro: 4,
  cinco: 5,
  seis: 6,
  sete: 7,
  oito: 8,
  nove: 9,
  dez: 10,
  onze: 11,
  doze: 12,
  quinze: 15,
  vinte: 20,
  trinta: 30,
  cinquenta: 50,
  cem: 100,
};
const NUM = `(\\d{1,5}|${Object.keys(NUMBER_WORDS).join("|")})`;
const toNumber = (token: string) =>
  /^\d+$/.test(token) ? Number(token) : (NUMBER_WORDS[token] ?? null);

const COMPANY_UNIT = "(?:funcionarios?|colaboradores?|empregados?|vidas)";
const PEOPLE_UNIT = "(?:pessoas?|vidas|membros|dependentes|integrantes)";

const EMERGENCY =
  /\b(dor no peito|dor forte no peito|falta de ar|nao consig\w* respirar|sem conseguir respirar|desmai\w*|convuls\w*|sangramento (forte|intenso)|sangrando muito|infarto|avc|derrame|engasgad\w*|perdeu a consciencia|inconsciente|overdose)\b/;
const HUMAN =
  /\b(falar|conversar|atendimento) com (um |uma |o |a |algum |alguma )?(atendente|humano|humana|pessoa|consultor|consultora|vendedor|vendedora|gerente|alguem( de verdade)?|gente de verdade)\b|\b(atendente|humano) (por favor|pf|pfv)\b|^(atendente|humano)$/;
const CARE_TERMS =
  "(pronto[ -]?atendimento|consulta(r)?|consultar|medic[oa]|doutor[a]?|atendimento medico|teleconsulta|video ?chamada)";
const CARE_REQUEST = new RegExp(
  [
    `\\b(quero|queria|preciso|precisava|gostaria|necessito|consigo|posso|tem como|da pra|da para|como (eu )?(faco|faz) (pra|para))\\b.{0,40}\\b${CARE_TERMS}`,
    `\\b(consulta|medic[oa]|atendimento|pronto[ -]?atendimento) (agora|ja|urgente|hoje)\\b`,
    `\\b(estou|to|tou|ta|esta|meu filho|minha filha|meu marido|minha esposa|minha mae|meu pai|ele|ela)\\b.{0,25}\\b(passando mal|com febre|febre|doente|vomitando|com dor|gripad[oa]|com diarreia|com tosse|ruim)\\b`,
    `^${CARE_TERMS}[ ?!.]*$`,
  ].join("|"),
);
// Pergunta sobre o produto, não pedido de atendimento: "o plano tem pronto atendimento?".
const PRODUCT_QUESTION =
  /\b(plano|planos|quanto|valor|preco|custa|mensalidade|inclui|incluso|cobre|cobertura|como funciona|funciona como|tem pronto|oferece|beneficio)\b/;
const CARE_URGENCY =
  /\b(agora|ja|urgente|hoje|passando mal|febre|doente|vomitando|com dor|gripad[oa])\b/;
const NO_REGISTRATION =
  /\b(nao (sou|tenho) (paciente|cadastro|plano|conta|cliente)|ainda nao (sou|tenho)|nunca (usei|fiz|me cadastrei)|nao sou cadastrad[oa]|nao tenho cpf cadastrado|primeira vez)\b/;
const BUY_NOW =
  /\b((quero|vou|bora|pode) (contratar|assinar|fechar|comprar|aderir|me cadastrar|fazer o cadastro)|como (eu )?(faco|faz|posso) (pra|para) (contratar|assinar|me cadastrar|cadastrar|pagar)|(manda|mande|envia|envie|passa|passe|me manda|me envia|me passa) (o |esse |aquele )?link|onde (eu )?(pago|assino|contrato|me cadastro)|quero (fazer )?(a )?(minha )?(primeira )?consulta gratis|quero o plano|quero (a |o )?(consulta|teste) gratis)\b/;
const ACCEPT =
  /^(sim|quero|aceito|pode ser|pode mandar|manda|bora|claro|ok|beleza|blz|fechado|vamos)\b/;
const OFFERED_LINK = /\b(link|portal|consulta gratis|primeira consulta)\b/;
const OBJECTION =
  /\b(caro|muito caro|ta caro|sem dinheiro|nao tenho dinheiro|vou pensar|deixa eu pensar|depois eu vejo|mais tarde eu vejo|nao confio|e golpe|golpe|ja tenho (plano|convenio)|tenho convenio|fidelidade|multa|nao sei se vale|sera que vale)\b/;
const PRICE =
  /\b(quanto (custa|e|fica|sai|ta)|qual (o )?(valor|preco)|valor|valores|preco|precos|mensalidade|tabela)\b/;
const GREETING =
  /^(oi+|ola|opa|eae|e ai|bom dia|boa tarde|boa noite|tudo bem|oi tudo bem|ola tudo bem|hello|hi)[ ,!.?]*(tudo bem|td bem|tudo bom|eva)?[ ,!.?]*$/;
const COMPANY =
  /\b(empresa|cnpj|pj|funcionarios?|colaboradores?|empregados?|minha equipe|nossa equipe)\b/;
const MEI = /\bmei\b/;
const FAMILY =
  /\b(familia|esposa|marido|filh[oa]s?|mae|pai|casal|esposo|companheir[oa]|sogr[oa]|avo|neto|neta)\b/;

function readLives(
  message: string,
  previousAssistant: string,
): { lives: number | null; companyUnit: boolean } {
  const company = new RegExp(`\\b${NUM} ${COMPANY_UNIT}\\b`).exec(message);
  if (company) return { lives: toNumber(company[1]), companyUnit: !/vidas/.test(company[0]) };
  const people = new RegExp(`\\b${NUM} ${PEOPLE_UNIT}\\b`).exec(message);
  if (people) return { lives: toNumber(people[1]), companyUnit: false };
  const somos = new RegExp(`\\bsomos (em )?${NUM}\\b`).exec(message);
  if (somos) return { lives: toNumber(somos[2]), companyUnit: false };
  const plus = new RegExp(`\\beu e mais ${NUM}\\b`).exec(message);
  if (plus) {
    const n = toNumber(plus[1]);
    return { lives: n === null ? null : n + 1, companyUnit: false };
  }
  const bare = new RegExp(`^${NUM}( (pessoas?|vidas))?[ .!]*$`).exec(message);
  if (bare && /\bquant[oa]s\b/.test(previousAssistant))
    return { lives: toNumber(bare[1]), companyUnit: false };
  return { lives: null, companyUnit: false };
}

const plan = (
  intent: ReceptiveTurnIntent,
  promptBlock: string,
  forcedMarker: ReceptiveForcedMarker,
  leadFields: ReceptiveTurnPlan["leadFields"],
  transferReason: string | null = null,
): ReceptiveTurnPlan => ({ intent, promptBlock, forcedMarker, leadFields, transferReason });

// "quero a consulta grátis" é a oferta de venda, não pedido de atendimento agora.
const FREE_CONSULT = /\b(gratis|gratuita|primeira consulta)\b/;
const isCareRequest = (text: string) =>
  CARE_REQUEST.test(text) &&
  ((!PRODUCT_QUESTION.test(text) && !FREE_CONSULT.test(text)) || CARE_URGENCY.test(text));

/**
 * Decide o rumo desta mensagem do cliente. A ordem é a de prioridade:
 * sintoma grave, pedido de pessoa, CPF pedido pelo sistema, pronto
 * atendimento, sem cadastro, conta grande, compra, CPF espontâneo,
 * tamanho do plano, objeção, preço, saudação.
 */
export function planReceptiveTurn(
  input: ReceptiveTurnInput,
  flags: ReceptiveTurnFlags,
): ReceptiveTurnPlan {
  const message = normalize(input.message);
  const previousAssistant = normalize(input.previousAssistant);
  const earlier = input.earlierUserMessages.map(normalize).filter(Boolean);
  const recent = earlier.slice(-6);
  const systemAskedCpf = previousAssistant.includes("confirme o cpf cadastrado");
  const careInRecentTurns = recent.slice(-3).some(isCareRequest);

  // Qualificação: tipo de cliente e número de vidas.
  const { lives, companyUnit } = readLives(message, previousAssistant);
  const context = [...recent, message].join(" \n ");
  const kind: "empresa" | "mei" | "pf" | null = MEI.test(context)
    ? "mei"
    : companyUnit || COMPANY.test(context)
      ? "empresa"
      : FAMILY.test(context) || lives !== null
        ? "pf"
        : null;
  const leadFields: ReceptiveTurnPlan["leadFields"] = {};
  if (
    kind &&
    (lives !== null || COMPANY.test(message) || MEI.test(message) || FAMILY.test(message))
  )
    leadFields.tipo_cliente = kind;
  if (lives !== null) leadFields.vidas = String(lives);

  const sendMagicLink = flags.magicLinkEnabled && flags.prontoEnabled;
  const portalLink = flags.clinicEnabled;

  if (EMERGENCY.test(message)) {
    return plan(
      "emergency",
      "\n\nSINTOMA GRAVE: a pessoa descreveu um sinal de emergência. Em uma ou duas frases, oriente ligar agora para o SAMU (192) ou ir ao pronto-socorro mais próximo. Não ofereça plano, não peça dados e não emita marcadores.",
      null,
      leadFields,
    );
  }

  if (HUMAN.test(message)) {
    return plan(
      "human",
      "\n\nPEDIDO DE ATENDIMENTO HUMANO: diga em uma frase que vai chamar uma pessoa da equipe e emita TRANSFER_LEAD.",
      "TRANSFER_LEAD",
      leadFields,
      "pediu_pessoa",
    );
  }

  if (input.messageHasCpf && (systemAskedCpf || isCareRequest(message) || careInRecentTurns)) {
    return plan(
      "care_cpf",
      flags.magicLinkEnabled
        ? "\n\nCPF PARA O PRONTO ATENDIMENTO: a pessoa respondeu ao pedido de CPF. Emita SEND_MAGIC_LINK sozinho em uma linha. Não repita o número e não diga que o cadastro foi confirmado."
        : "\n\nCPF PARA O PRONTO ATENDIMENTO: não confira CPF por aqui. Não repita o número e não diga que o cadastro foi confirmado. Diga em uma frase que pelo portal a pessoa entra e inicia o atendimento, e emita OPEN_EVA_PATIENT_REGISTRATION em uma linha isolada.",
      flags.magicLinkEnabled
        ? "SEND_MAGIC_LINK"
        : portalLink
          ? "OPEN_EVA_PATIENT_REGISTRATION"
          : null,
      {},
    );
  }

  if (isCareRequest(message)) {
    if (sendMagicLink) {
      return plan(
        "care_now",
        "\n\nPEDIDO DE PRONTO ATENDIMENTO:\nA pessoa pediu atendimento médico agora. Não ofereça plano nem faça perguntas de venda nesta resposta. Emita SEND_MAGIC_LINK sozinho em uma linha; o sistema pede o CPF com segurança e envia o link da videochamada se a pessoa já for paciente. Se ela disser que ainda não tem cadastro, emita OPEN_EVA_PATIENT_REGISTRATION: o link do portal leva ao cadastro e à primeira consulta grátis.",
        "SEND_MAGIC_LINK",
        leadFields,
      );
    }
    return plan(
      "care_now",
      "\n\nPEDIDO DE ATENDIMENTO MÉDICO:\nA pessoa pediu atendimento médico agora. Não ofereça plano nem faça perguntas de venda nesta resposta. Diga em uma frase que pelo portal ela entra (ou faz o cadastro, com a primeira consulta grátis) e inicia o atendimento, e emita OPEN_EVA_PATIENT_REGISTRATION em uma linha isolada.",
      portalLink ? "OPEN_EVA_PATIENT_REGISTRATION" : null,
      leadFields,
    );
  }

  if (NO_REGISTRATION.test(message) && (systemAskedCpf || careInRecentTurns)) {
    return plan(
      "no_registration",
      "\n\nAINDA NÃO É PACIENTE: a pessoa queria atendimento e ainda não tem cadastro. Não peça CPF de novo e não ofereça plano agora. Diga em uma frase que pelo link do portal ela faz o cadastro e a primeira consulta grátis, e emita OPEN_EVA_PATIENT_REGISTRATION em uma linha isolada.",
      portalLink ? "OPEN_EVA_PATIENT_REGISTRATION" : null,
      leadFields,
    );
  }

  const route = decideSalesRoute({ tipo_cliente: kind ?? undefined, vidas: lives ?? undefined });
  const unknownKindLarge = kind === null && lives !== null && lives > 5;
  if (route.transfer || unknownKindLarge) {
    return plan(
      "large_account",
      "\n\nCONTA GRANDE: empresa com 5 vidas ou mais, ou família com 6 pessoas ou mais, é fechada por um consultor. Diga em uma frase que vai chamar um consultor da equipe para montar o plano e emita TRANSFER_LEAD.",
      "TRANSFER_LEAD",
      leadFields,
      route.reason ?? "6_ou_mais_pessoas",
    );
  }

  const accepted = isOfferAcceptance(input.message, input.previousAssistant, {
    requireQuestion: !flags.acceptOfferWithoutQuestion,
  });
  if (BUY_NOW.test(message) || accepted) {
    return plan(
      "buy_now",
      "\n\nQUER CONTRATAR OU FAZER A CONSULTA GRÁTIS: não faça mais perguntas. Emita OPEN_EVA_PATIENT_REGISTRATION em uma linha isolada; o sistema envia o link seguro do portal, onde a pessoa faz o cadastro, a primeira consulta grátis e, se quiser, contrata e paga.",
      portalLink ? "OPEN_EVA_PATIENT_REGISTRATION" : null,
      leadFields,
    );
  }

  if (input.messageHasCpf) {
    return plan(
      "cpf_unsolicited",
      "\n\nCPF NÃO PEDIDO: a pessoa mandou um número parecido com CPF sem que ele fosse pedido. Não repita o número e não confirme cadastro. Diga em uma frase que não precisa mandar CPF por aqui, porque o cadastro é feito no portal com segurança, e emita OPEN_EVA_PATIENT_REGISTRATION em uma linha isolada.",
      portalLink ? "OPEN_EVA_PATIENT_REGISTRATION" : null,
      {},
    );
  }

  if (lives !== null && kind) {
    const who =
      kind === "empresa"
        ? `EMPRESA COM ${lives} ${lives === 1 ? "VIDA" : "VIDAS"}: contrata sozinha no portal (Plano Empresa, preço por vida deste prompt).`
        : `${lives} ${lives === 1 ? "PESSOA" : "PESSOAS"}: contrata sozinha no portal com o plano deste prompt que cobre esse número de pessoas.`;
    return plan(
      "sizing",
      `\n\nTAMANHO DO PLANO — ${who} Não transfira para consultor. Diga o plano e o preço em uma frase e convide para a primeira consulta grátis pelo link do portal.`,
      null,
      leadFields,
    );
  }

  if (OBJECTION.test(message)) {
    return plan(
      "objection",
      "\n\nOBJEÇÃO: responda em até duas frases curtas, com empatia e só com fatos deste prompt (primeira consulta grátis, sem taxa de adesão, médico 24 horas sem sair de casa). Nunca ofereça desconto. Termine com uma única pergunta convidando para a consulta grátis pelo link do portal.",
      null,
      leadFields,
    );
  }

  if (PRICE.test(message)) {
    return plan(
      "price",
      "\n\nPERGUNTA DE PREÇO: responda com o preço em uma frase, usando só os planos deste prompt. Se ainda não sabe para quantas pessoas é, dê o preço do Individual e pergunte só para quantas pessoas seria. Lembre que a primeira consulta é grátis.",
      null,
      leadFields,
    );
  }

  if (GREETING.test(message) && earlier.length === 0) {
    return plan(
      "greeting",
      "\n\nPRIMEIRO CONTATO: responda em no máximo duas frases: cumprimente, apresente-se como a Eva da MobiMedical (médico 24 horas pelo celular) e pergunte só para quem seria o atendimento (só você, sua família ou sua empresa).",
      null,
      leadFields,
    );
  }

  return plan("other", "", null, leadFields);
}

/**
 * "sim", "quero", "pode mandar" logo depois de a Eva oferecer o link ou a consulta grátis.
 * Por padrão a oferta precisa ser uma pergunta; o lead de anúncio aceita também um convite
 * sem pergunta ("responda 'quero' que eu mando o link").
 */
export function isOfferAcceptance(
  message: string | null | undefined,
  previousAssistant: string | null | undefined,
  options: { requireQuestion?: boolean } = {},
): boolean {
  const reply = normalize(message);
  const offer = normalize(previousAssistant);
  return (
    ACCEPT.test(reply) &&
    OFFERED_LINK.test(offer) &&
    (options.requireQuestion === false || offer.includes("?"))
  );
}

const VENDA_OFFERED = /\b(cadastro|pix)\b/;

/**
 * Só na venda autônoma (flag ligada): "sim" a uma oferta de cadastro ou PIX no chat também vale
 * como aceite. Fora dela, "cadastro" e "pix" não contam (ex.: "Você já fez seu cadastro?").
 */
export function isVendaOfferAcceptance(
  message: string | null | undefined,
  previousAssistant: string | null | undefined,
): boolean {
  const offer = normalize(previousAssistant);
  return ACCEPT.test(normalize(message)) && VENDA_OFFERED.test(offer) && offer.includes("?");
}

/** Garante o marcador escolhido pelo servidor na resposta do modelo. */
export function applyForcedMarker(aiResponse: string, marker: ReceptiveForcedMarker): string {
  if (!marker) return aiResponse;
  const present = new RegExp(`^[ \\t]*${marker}[ \\t]*$`, "m").test(aiResponse);
  if (marker === "TRANSFER_LEAD")
    return aiResponse.includes(marker) ? aiResponse : `${aiResponse}\n${marker}`;
  if (present) return aiResponse;
  // O texto do modelo que não trouxe o marcador não segue junto: ele costuma
  // ser a abordagem de venda que este turno não deve ter.
  return marker;
}
