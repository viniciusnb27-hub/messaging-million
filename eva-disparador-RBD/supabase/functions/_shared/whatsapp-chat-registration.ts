// MobiMedical pelo WhatsApp (flag eva.whatsapp_cadastro_chat): cadastro, PIN e pagamento
// pelo chat. Os passos são determinísticos (máquina de estados por conversa, gravada em
// private.eva_whatsapp_chat_sessions); a IA só conversa fora dos passos (dúvidas e
// objeções). CPF, PIN, código e nascimento chegam aqui já tirados da mensagem
// (whatsapp-chat-sensitive.ts) e lacrados; nunca entram numa resposta, num log ou na IA.
// O paciente nasce pelas mesmas peças do portal e o pagamento usa a mesma Edge do portal
// (eva-patient-plan-checkout), por uma sessão nativa de 10 minutos do titular.
import {
  isValidCpf,
  onlyDigits,
  type SealedInput,
  type SensitiveKind,
} from "./whatsapp-chat-sensitive.ts";

export type ChatSessionView = {
  id: string;
  flow: string;
  step: string;
  returnStep: string | null;
  status: string;
  invalidCount: number;
  fullName: string | null;
  hasBirthDate: boolean;
  hasCpf: boolean;
  dependents: { name: string }[];
  draftDependentName: string | null;
  consentAccepted: boolean;
  pinPending: boolean;
  registered: boolean;
  holderPhone: boolean;
  pinConfigured: boolean;
  authorized: boolean;
  pinLocked: boolean;
  otpVerified: boolean;
  planCode: string | null;
  checkoutStatus: string | null;
  paid: boolean;
};

export type PlanOption = { planCode: string; amountCents: number; totalLives: number };

export type ChatRpcResult = { data: unknown; error: { code?: string; message?: string } | null };

export type PortalAuth = { accessToken: string; proof: string };

export type NativeSession = { accessToken: string; sessionId: string; signOut(): Promise<void> };

export type ChatDeps = {
  rpc(fn: string, args: Record<string, unknown>): Promise<ChatRpcResult>;
  /** HMAC(pepper, "account-pin", pin), the portal's PIN secret; null without the pepper. */
  pinSecret(pin: string): Promise<string | null>;
  createPatientUser(input: {
    phone: string;
    fullName: string;
    challengeId: string;
    sessionId: string;
  }): Promise<string | null>;
  rebindPatientUser(input: {
    userId: string;
    challengeId: string;
    sessionId: string;
  }): Promise<boolean>;
  setNativeCredential(userId: string, version: number): Promise<boolean>;
  signInNative(input: {
    phone: string;
    userId: string;
    version: number;
  }): Promise<NativeSession | null>;
  callPortalEdge(
    fn: string,
    body: Record<string, unknown>,
    auth: PortalAuth,
  ): Promise<{ status: number; body: unknown }>;
  callPortalRpc(
    fn: string,
    args: Record<string, unknown>,
    auth: PortalAuth,
  ): Promise<ChatRpcResult>;
  sha256Hex(value: string): Promise<string>;
  randomHex(bytes: number): string;
  links: { terms: string; privacy: string; portal: string };
  /**
   * Flag eva.chat_aceite_fidelidade: o texto do aceite cita a fidelidade de 12 meses e a multa.
   * Preenchido a cada turno por loadFidelityNotice; ausente = texto de sempre.
   */
  fidelityNotice?: boolean;
  log(event: string, context?: Record<string, unknown>): void;
};

/**
 * A message to send. Without destination it is the reply in this conversation; with
 * destination it goes to that number (the code for the registered WhatsApp), never stored.
 */
export type ChatOutbound = {
  text: string;
  auditContent?: string;
  destination?: string;
  /**
   * Faixa transacional 1:1 da F7 (motivo/origem) para um destino que ainda não tem vínculo
   * com a empresa, como o número novo na troca de número. Quem envia repassa ao
   * deliverTextMessage; sem isto, o envio segue o guarda de sempre.
   */
  transactional?: { reason: "troca_numero"; origin: "sistema" };
};

export type ChatTurnResult =
  /** Not a chat step: the normal flow (and the AI) answers. */
  | { kind: "pass"; enabled: boolean; unusedSealedCpf: string | null }
  /** A question in the middle of a step: the AI answers and the step prompt follows. */
  | { kind: "llm"; reminder: string }
  /** The step answered: send these messages, no AI. */
  | {
      kind: "reply";
      messages: ChatOutbound[];
      handoff: boolean;
      /**
       * Se uma mensagem com destination (o código no WhatsApp cadastrado) não puder ser
       * enviada: a Edge restaura o passo anterior e responde esse texto, nunca em silêncio.
       */
      deliveryFailure?: { text: string; restore: Record<string, unknown> };
    };

export type Ctx = {
  deps: ChatDeps;
  conversationId: string;
  sealed: SealedInput | null;
  text: string;
  answer: string;
  phoneHasAccount: boolean;
};

export type SaveResult = {
  session: ChatSessionView | null;
  cpfStatus: string | null;
  errorCode: string | null;
};

const PLAN_LABELS: Record<string, string> = {
  INDIVIDUAL: "Individual",
  DUAL: "Duplo",
  FAMILY: "Familiar",
  FAMILY_PLUS_1: "Familiar +1",
  FAMILY_PLUS_2: "Familiar +2",
};

const HUMAN_HINT = "\n\nSe preferir, responda ATENDENTE para falar com uma pessoa.";

/** Which secret the current step expects; the webhook seals only that one (and CPFs). */
export function expectedSensitiveKind(step: string | null | undefined): SensitiveKind | null {
  switch (step) {
    case "ASK_BIRTH_DATE":
    case "DEP_BIRTH_DATE":
      return "BIRTH_DATE";
    case "ASK_CPF":
    case "DEP_CPF":
      return "CPF";
    case "PIN_CREATE":
    case "PIN_CONFIRM":
    case "PIN_VERIFY":
    case "PIN_NEW":
    case "PIN_NEW_CONFIRM":
    case "PHONE_CHANGE_PIN":
      return "PIN";
    case "OTP_VERIFY":
    case "PHONE_CHANGE_OTP":
      return "OTP";
    default:
      return null;
  }
}

const ACCOUNT_QUESTION =
  /(ja (tenho|fiz|estou|me cadastrei)|esta(ou)? (ativ|cadastrad)|cadastro (ja )?(esta )?(ativ|conclu|feito|pronto|ok)|consegui (me )?cadastrar|concluir? (o )?cadastro|conta (esta )?ativa|tenho (um )?cadastro|estou cadastrad)/;

/** Pergunta curta sobre o próprio cadastro ("já tenho cadastro?", "meu cadastro está ativo?"). */
export function isAccountQuestion(answer: string): boolean {
  return (
    answer.length > 0 &&
    answer.length <= 160 &&
    /cadastr|conta|ativ/.test(answer) &&
    ACCOUNT_QUESTION.test(answer)
  );
}

/** Resposta para o resultado de eva_whatsapp_chat_account_status; null cai no fluxo normal. */
export function accountStatusText(
  status: Record<string, unknown> | null,
  portal: string,
): string | null {
  if (status?.outcome === "ACTIVE")
    return status.hasPlan === true
      ? "Sim, o seu cadastro na MobiMedical está ativo e o seu plano também. Posso ajudar com uma consulta?"
      : `Sim, o seu cadastro na MobiMedical está ativo. Você ainda não tem um plano ativo: quer ver os planos? Também dá para contratar pelo portal (${portal}).`;
  if (status?.outcome === "NONE")
    return "Não encontrei um cadastro ativo ligado a este celular. Se você se cadastrou com outro número, me avise. Se quiser se cadastrar agora, é só pedir.";
  return null;
}

export function normalizeAnswer(text: string): string {
  return text
    .toLowerCase()
    .normalize("NFD")
    .replace(/[̀-ͯ]/g, "")
    .replace(/\[[^\]]*\]/g, " ")
    .replace(/[!.,;:)(*_~]+/g, " ")
    .replace(/\s+/g, " ")
    .trim();
}

const isCancel = (a: string) =>
  /^(cancelar|cancela|cancelar cadastro|desistir|desisto|parar)$/.test(a);
const isBack = (a: string) => /^(voltar|volta|anterior|corrigir)$/.test(a);
const isHuman = (a: string) => /\b(atendente|humano|falar com (uma )?pessoa|consultor)\b/.test(a);
const isYes = (a: string) =>
  /^(sim|s|claro|quero|pode|ok|isso|confirmo|confirmar|confirma|correto|certo|bora|vamos)\b/.test(
    a,
  );
const isNo = (a: string) => /^(nao|n|nenhum|nenhuma|so eu|apenas eu|sem dependentes?)\b/.test(a);
const isAuthorize = (a: string) => /^(eu )?autorizo\b/.test(a);
const isForgotPin = (a: string) =>
  /\b(esqueci|redefinir|trocar|novo) (o |meu |a minha |minha )?(pin|senha)\b|^esqueci$|^reenviar$|^codigo$|^(me )?(manda|envia) (o |um )?codigo$/.test(
    a,
  );
/** "Quero trocar meu número", "mudar o celular", "novo WhatsApp"... */
export const isPhoneChange = (a: string) =>
  /\b(trocar|troca|mudar|muda|alterar|atualizar|novo|nova) (de |o |meu |minha |a |do |da )?(numero|celular|telefone|whatsapp|zap|contato)\b/.test(
    a,
  ) || /\b(numero|celular|telefone|whatsapp) novo\b/.test(a);
const isLinkRequest = (a: string) => /\b(link|pix|pagar|pagamento|copia e cola|de novo)\b/.test(a);
const isQuestion = (text: string, a: string) =>
  text.includes("?") ||
  /^(como|quanto|quanta|qual|quais|o que|oque|por que|porque|pq|onde|quando|posso|tem|e se|da pra|existe)\b/.test(
    a,
  );

export function firstName(fullName: string | null | undefined): string {
  return (fullName ?? "").trim().split(/\s+/)[0] ?? "";
}

export function parseFullName(text: string): string | null {
  const name = text.trim().replace(/\s+/g, " ");
  if (name.length < 3 || name.length > 120 || /\d|\[|@/.test(name)) return null;
  if (!/^[\p{L}][\p{L}'´`.\- ]+$/u.test(name)) return null;
  return name.split(" ").filter((part) => /\p{L}{2,}/u.test(part)).length >= 2 ? name : null;
}

/** dd/mm/aaaa (or dd/mm/aa) to ISO and age at "today" in São Paulo. */
export function parseBirthDate(
  value: string,
  now = new Date(),
): { iso: string; age: number } | null {
  const match = /^(\d{2})\/(\d{2})\/(\d{2}|\d{4})$/.exec(value);
  if (!match) return null;
  const today = new Date(now.toLocaleString("en-US", { timeZone: "America/Sao_Paulo" }));
  let year = Number(match[3]);
  if (match[3].length === 2) year += year > today.getFullYear() % 100 ? 1900 : 2000;
  const month = Number(match[2]);
  const day = Number(match[1]);
  const date = new Date(Date.UTC(year, month - 1, day));
  if (
    date.getUTCFullYear() !== year ||
    date.getUTCMonth() !== month - 1 ||
    date.getUTCDate() !== day
  )
    return null;
  if (year < 1900) return null;
  let age = today.getFullYear() - year;
  if (today.getMonth() + 1 < month || (today.getMonth() + 1 === month && today.getDate() < day))
    age -= 1;
  if (age < 0) return null;
  return { iso: `${year}-${match[2]}-${match[1]}`, age };
}

const COMMON_PINS = new Set([
  "0852",
  "1004",
  "1010",
  "1230",
  "1357",
  "1470",
  "2468",
  "2580",
  "3690",
  "6969",
  "7410",
  "9630",
]);

/** Same rule as src/lib/patient-pin-policy.ts (the portal and its BFF). */
export function isTrivialPin(pin: string): boolean {
  if (!/^\d{4}$/.test(pin)) return true;
  const digits = [...pin].map(Number);
  if (digits.every((digit) => digit === digits[0])) return true;
  const step = digits[1] - digits[0];
  if (
    Math.abs(step) === 1 &&
    digits.every((digit, index) => index === 0 || digit - digits[index - 1] === step)
  )
    return true;
  if (pin[0] === pin[2] && pin[1] === pin[3]) return true;
  if (pin[0] === pin[1] && pin[2] === pin[3]) return true;
  if (pin[0] === pin[3] && pin[1] === pin[2]) return true;
  const year = Number(pin);
  if (year >= 1950 && year <= 2039) return true;
  return COMMON_PINS.has(pin);
}

export function formatCents(cents: number): string {
  return `R$ ${(cents / 100).toFixed(2).replace(".", ",")}`;
}

/**
 * Aviso de fidelidade e multa do aceite (flag eva.chat_aceite_fidelidade). Só as regras de
 * docs/empresa/regras-comerciais.md §3 e §4; a redação final é decisão do dono (advogado).
 */
export const FIDELITY_NOTICE = [
  "Fidelidade de 12 meses: o plano mensal tem fidelidade de 12 meses, contada da ativação (primeiro pagamento confirmado). Depois disso, continua mês a mês, sem nova fidelidade.",
  "Multa: se você cancelar antes de completar os 12 meses, paga multa de 30% da mensalidade sobre os meses que faltarem (o mês em curso conta como usado). Exemplo: plano de R$ 39,90 cancelado no 5º mês, 7 meses sem uso, multa de R$ 83,79.",
].join("\n");

/**
 * The exact consent text shown in the chat; its SHA-256 is recorded with the acceptance.
 * Com fidelityNotice o texto (e portanto o hash) é outro: a prova mostra o que o cliente leu.
 */
export function consentText(links: ChatDeps["links"], fidelityNotice = false): string {
  return [
    "Para criar sua conta, preciso da sua autorização.",
    "",
    `Ao responder AUTORIZO, você concorda com os Termos de Uso (${links.terms}) e a Política de Privacidade (${links.privacy}) da MobiMedical/EVA e autoriza criar seu acesso ao Portal MobiMedical com este celular. Seus dados de cadastro, compras e conversas são usados para o cadastro, o atendimento e a oferta de serviços e planos, e ficam guardados por 5 anos, como diz a Política. Você pode pedir acesso, correção ou exclusão a qualquer momento, ou parar de receber mensagens respondendo SAIR.`,
    ...(fidelityNotice ? ["", FIDELITY_NOTICE] : []),
    "",
    "Responda AUTORIZO para continuar.",
  ].join("\n");
}

/** Lê a flag do aviso de fidelidade; qualquer falha mantém o texto de sempre. */
export async function loadFidelityNotice(deps: ChatDeps, conversationId: string): Promise<void> {
  try {
    const result = await deps.rpc("eva_whatsapp_chat_aceite_fidelidade", {
      p_conversation_id: conversationId,
    });
    deps.fidelityNotice = !result.error && result.data === true;
  } catch {
    deps.fidelityNotice = false;
  }
}

export function promptFor(
  step: string,
  session: ChatSessionView | null,
  links: ChatDeps["links"],
  fidelityNotice = false,
): string {
  const name = firstName(session?.fullName);
  const dependent = session?.draftDependentName ?? "o dependente";
  switch (step) {
    case "ASK_NAME":
      return "Qual é o seu nome completo?";
    case "ASK_BIRTH_DATE":
      return `${name ? `Obrigada, ${name}! ` : ""}Qual é a sua data de nascimento? Use dia/mês/ano, por exemplo 25/03/1985.`;
    case "ASK_CPF":
      return "Agora me envie o seu CPF (só os números). Ele fica protegido e não aparece no histórico da conversa.";
    case "ASK_DEPENDENTS":
      return "Quer incluir dependentes no plano (familiares)? Responda SIM ou NÃO.";
    case "DEP_NAME":
      return "Qual é o nome completo do dependente?";
    case "DEP_BIRTH_DATE":
      return `Qual é a data de nascimento de ${dependent}? Use dia/mês/ano.`;
    case "DEP_CPF":
      return `E o CPF de ${dependent} (só os números)?`;
    case "DEP_PHONE":
      return `Qual é o celular (WhatsApp) de ${dependent}, com DDD? Ele será o número seguro de ${dependent} para ser atendido. Se for menor sem celular, responda MEU para usar o seu.`;
    case "ASK_CONSENT":
      return consentText(links, fidelityNotice);
    case "PIN_CREATE":
      return "Último passo: crie um PIN de 4 números. Ele protege sua conta, serve para entrar no portal com seu CPF e para confirmar pagamentos por aqui. Evite sequências como 1234 ou números repetidos como 1111.";
    case "PIN_CONFIRM":
    case "PIN_NEW_CONFIRM":
      return "Digite o PIN de novo para confirmar.";
    case "PIN_VERIFY":
      return "Você está falando de um número diferente do cadastrado. Por segurança, digite o PIN de 4 números da sua conta, ou responda CÓDIGO para receber um código no WhatsApp cadastrado.";
    case "OTP_VERIFY":
      return "Digite o código de 6 números que enviei para o WhatsApp cadastrado.";
    case "PIN_NEW":
      return "Crie um PIN novo de 4 números.";
    case "PHONE_CHANGE_PIN":
      return "Para trocar o número da sua conta, digite primeiro o PIN de 4 números.";
    case "PHONE_CHANGE_NEW":
      return "Qual é o número novo de WhatsApp, com DDD? Por exemplo: 11 91234-5678.";
    case "PHONE_CHANGE_OTP":
      return "Digite aqui o código de 6 números que enviei para o número novo.";
    case "B2B_LIVES":
      return "Quantas pessoas (vidas) a empresa quer incluir?";
    case "PLAN_CONFIRM":
      return "Responda SIM para gerar o link de pagamento ou NÃO para escolher outro plano.";
    default:
      return "";
  }
}

const PREVIOUS_STEP: Record<string, string> = {
  ASK_BIRTH_DATE: "ASK_NAME",
  ASK_CPF: "ASK_BIRTH_DATE",
  ASK_DEPENDENTS: "ASK_CPF",
  DEP_NAME: "ASK_DEPENDENTS",
  DEP_BIRTH_DATE: "DEP_NAME",
  DEP_CPF: "DEP_BIRTH_DATE",
  DEP_PHONE: "DEP_CPF",
  ASK_CONSENT: "ASK_DEPENDENTS",
  PIN_CREATE: "ASK_CONSENT",
  PIN_CONFIRM: "PIN_CREATE",
  PLAN_CONFIRM: "PLAN_CHOOSE",
  B2B_LIVES: "PLAN_CHOOSE",
  PIN_NEW_CONFIRM: "PIN_NEW",
};

export const reply = (...texts: string[]): ChatTurnResult => ({
  kind: "reply",
  messages: texts.filter(Boolean).map((text) => ({ text })),
  handoff: false,
});

export function asObject(value: unknown): Record<string, unknown> | null {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : null;
}

export async function rpcObject(deps: ChatDeps, fn: string, args: Record<string, unknown>) {
  const { data, error } = await deps.rpc(fn, args);
  if (error) {
    deps.log("whatsapp_chat_rpc_failed", { fn, code: error.code ?? null });
    return null;
  }
  return asObject(data);
}

export async function save(ctx: Ctx, patch: Record<string, unknown>): Promise<SaveResult> {
  const { data, error } = await ctx.deps.rpc("eva_whatsapp_chat_session_save", {
    p_conversation_id: ctx.conversationId,
    p_patch: { touch: true, ...patch },
  });
  if (error) {
    const code =
      typeof error.message === "string" &&
      /^(whatsapp_chat|patient_dependent)_[a-z_]+$/.test(error.message)
        ? error.message
        : "unavailable";
    if (code === "unavailable")
      ctx.deps.log("whatsapp_chat_save_failed", { code: error.code ?? null });
    return { session: null, cpfStatus: null, errorCode: code };
  }
  const value = asObject(data);
  return {
    session: (asObject(value?.session) as ChatSessionView | null) ?? null,
    cpfStatus: typeof value?.cpfStatus === "string" ? value.cpfStatus : null,
    errorCode: value?.enabled === false ? "disabled" : null,
  };
}

const unavailable = () =>
  reply(
    "Não consegui continuar agora. Tente de novo em alguns minutos ou responda ATENDENTE para falar com uma pessoa.",
  );

async function invalid(ctx: Ctx, session: ChatSessionView, help: string): Promise<ChatTurnResult> {
  const count = session.invalidCount + 1;
  await save(ctx, { invalidCount: count });
  return reply(`${help}${count >= 3 ? HUMAN_HINT : ""}`);
}

async function goTo(
  ctx: Ctx,
  session: ChatSessionView,
  step: string,
  patch: Record<string, unknown> = {},
  lead = "",
): Promise<ChatTurnResult> {
  const saved = await save(ctx, { step, invalidCount: 0, ...patch });
  if (!saved.session) return unavailable();
  const prompt = promptFor(step, saved.session, ctx.deps.links, ctx.deps.fidelityNotice === true);
  return reply(lead ? `${lead}\n\n${prompt}`.trim() : prompt);
}

async function planOptions(ctx: Ctx, dependents: number): Promise<PlanOption[]> {
  const { data, error } = await ctx.deps.rpc("eva_whatsapp_chat_plan_options", {
    p_conversation_id: ctx.conversationId,
  });
  if (error || !Array.isArray(data)) return [];
  return data
    .map((item) => asObject(item))
    .filter(
      (item): item is Record<string, unknown> =>
        !!item &&
        typeof item.planCode === "string" &&
        item.planCode in PLAN_LABELS &&
        Number.isSafeInteger(item.amountCents) &&
        Number.isSafeInteger(item.totalLives),
    )
    .map((item) => ({
      planCode: item.planCode as string,
      amountCents: item.amountCents as number,
      totalLives: item.totalLives as number,
    }))
    .filter((plan) => plan.totalLives >= 1 + dependents);
}

function planMenu(options: PlanOption[]): string {
  const lines = options.map(
    (plan, index) =>
      `${index + 1}. ${PLAN_LABELS[plan.planCode]}: ${formatCents(plan.amountCents)} por mês (${plan.totalLives === 1 ? "1 pessoa" : `até ${plan.totalLives} pessoas`})`,
  );
  return [
    "Agora escolha o seu plano:",
    ...lines,
    "",
    "Responda com o número. Para plano de empresa, responda EMPRESA.",
  ].join("\n");
}

async function showPlans(ctx: Ctx, session: ChatSessionView, lead = ""): Promise<ChatTurnResult> {
  const options = await planOptions(ctx, session.dependents.length);
  if (!options.length) {
    await save(ctx, { status: "HUMAN" });
    return {
      kind: "reply",
      messages: [
        {
          text: `${lead ? `${lead}\n\n` : ""}Para montar o plano certo para você, vou chamar um atendente.`,
        },
      ],
      handoff: true,
    };
  }
  const saved = await save(ctx, {
    flow: "CHECKOUT",
    step: "PLAN_CHOOSE",
    returnStep: "",
    invalidCount: 0,
  });
  if (!saved.session) return unavailable();
  return reply(lead, planMenu(options));
}

/**
 * Leva ao PLAN_CONFIRM com um plano já escolhido. O valor vem só de
 * eva_whatsapp_chat_plan_options (private.eva_patient_plan_offer_terms); nada é cobrado aqui:
 * o PIX só sai quando a pessoa responde SIM (e confirma o PIN), pelo checkout() de sempre.
 * Devolve null quando o plano não está na tabela para esta pessoa (quem chama mostra o menu).
 */
async function confirmPlan(
  ctx: Ctx,
  session: ChatSessionView,
  planCode: string,
  lead = "",
): Promise<ChatTurnResult | null> {
  const options = await planOptions(ctx, session.dependents.length);
  const plan = options.find((option) => option.planCode === planCode);
  if (!plan) return null;
  const saved = await save(ctx, {
    flow: "CHECKOUT",
    step: "PLAN_CONFIRM",
    returnStep: "",
    planCode: plan.planCode,
    invalidCount: 0,
  });
  if (!saved.session) return unavailable();
  const names = saved.session.dependents.map((dependent) => dependent.name);
  return reply(
    lead,
    `Plano ${PLAN_LABELS[plan.planCode]}: ${formatCents(plan.amountCents)} por mês.${names.length ? ` Dependentes: ${names.join(", ")}.` : ""}`,
    promptFor("PLAN_CONFIRM", saved.session, ctx.deps.links),
  );
}

/** Runs one portal call through a 10-minute native session of the account holder. */
export async function withNativeSession<T>(
  ctx: Ctx,
  run: (auth: PortalAuth) => Promise<T>,
): Promise<{ ok: true; value: T } | { ok: false; reason: string }> {
  const { deps, conversationId } = ctx;
  const native = await rpcObject(deps, "eva_whatsapp_chat_native_context", {
    p_conversation_id: conversationId,
  });
  if (
    native?.outcome !== "READY" ||
    typeof native.userId !== "string" ||
    typeof native.phone !== "string"
  )
    return {
      ok: false,
      reason: typeof native?.outcome === "string" ? native.outcome : "UNAVAILABLE",
    };
  const version = Number(native.credentialVersion) || 1;
  if (native.needsCredential === true) {
    if (!(await deps.setNativeCredential(native.userId, version)))
      return { ok: false, reason: "CREDENTIAL" };
    await deps.rpc("eva_whatsapp_chat_native_credential_mark", {
      p_conversation_id: conversationId,
    });
  }
  const session = await deps.signInNative({ phone: native.phone, userId: native.userId, version });
  if (!session) return { ok: false, reason: "SIGN_IN" };
  const token = deps.randomHex(32);
  const proof = deps.randomHex(32);
  const tokenHash = await deps.sha256Hex(token);
  try {
    const opened = await rpcObject(deps, "eva_whatsapp_chat_device_open", {
      p_conversation_id: conversationId,
      p_native_session_id: session.sessionId,
      p_token_hash: tokenHash,
      p_proof_hash: await deps.sha256Hex(proof),
    });
    if (opened?.outcome !== "OPEN") return { ok: false, reason: "DEVICE" };
    try {
      return { ok: true, value: await run({ accessToken: session.accessToken, proof }) };
    } finally {
      await deps.rpc("eva_whatsapp_chat_device_close", {
        p_conversation_id: conversationId,
        p_token_hash: tokenHash,
      });
    }
  } finally {
    await session.signOut().catch(() => undefined);
  }
}

/** Deterministic UUID for the checkout request, so asking for the link again replays it. */
async function checkoutIdempotencyKey(
  deps: ChatDeps,
  sessionId: string,
  planCode: string,
): Promise<string> {
  const hex = await deps.sha256Hex(`eva:whatsapp-chat:checkout:${sessionId}:${planCode}`);
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-4${hex.slice(13, 16)}-${((parseInt(hex[16], 16) & 3) | 8).toString(16)}${hex.slice(17, 20)}-${hex.slice(20, 32)}`;
}

async function checkout(ctx: Ctx, session: ChatSessionView): Promise<ChatTurnResult> {
  const input = await rpcObject(ctx.deps, "eva_whatsapp_chat_checkout_input", {
    p_conversation_id: ctx.conversationId,
  });
  if (
    input?.outcome !== "READY" ||
    typeof input.planCode !== "string" ||
    !Array.isArray(input.dependentCpfs)
  )
    return unavailable();
  const planCode = input.planCode;
  const idempotencyKey = await checkoutIdempotencyKey(ctx.deps, session.id, planCode);
  const request: Record<string, unknown> = {
    plan_code: planCode,
    dependent_cpfs: input.dependentCpfs,
    idempotency_key: idempotencyKey,
  };
  // Dependente exige celular (20261028520000): um por CPF, na mesma ordem, como o portal.
  if (input.dependentCpfs.length && Array.isArray(input.dependentPhones))
    request.dependent_phones = input.dependentPhones;
  const result = await withNativeSession(ctx, (auth) =>
    ctx.deps.callPortalEdge("eva-patient-plan-checkout", request, auth),
  );
  if (!result.ok) {
    ctx.deps.log("whatsapp_chat_checkout_session_unavailable", { reason: result.reason });
    return reply(
      "Não consegui abrir o pagamento agora. Responda LINK em alguns minutos para tentar de novo." +
        HUMAN_HINT,
    );
  }
  const body = asObject(result.value.body);
  const status = typeof body?.status === "string" ? body.status : null;
  if (result.value.status < 300 && status) {
    await save(ctx, {
      flow: "CHECKOUT",
      step: "AWAITING_PAYMENT",
      checkoutStatus: status,
      invalidCount: 0,
    });
    if (status === "CREATED" && typeof body?.paymentUrl === "string") {
      const pix = asObject(body.pix);
      const copyPaste = typeof pix?.copyPaste === "string" ? pix.copyPaste : null;
      return reply(
        `Pronto! Este é o link de pagamento do plano ${PLAN_LABELS[planCode]}:\n${body.paymentUrl}`,
        ...(copyPaste ? ["PIX copia e cola:", copyPaste] : []),
        "Assim que o pagamento for confirmado, eu te aviso por aqui. Se precisar do link de novo, responda LINK.",
      );
    }
    if (status === "DRAFT_PREPARED")
      return reply(
        "Seu pedido do plano foi registrado. O pagamento por aqui ainda não está liberado: um atendente vai te enviar o link de pagamento.",
      );
    return reply(
      "Estou gerando seu link de pagamento. Responda LINK em alguns minutos para recebê-lo.",
    );
  }
  const error = asObject(body?.error);
  const code = typeof error?.code === "string" ? error.code : "unavailable";
  ctx.deps.log("whatsapp_chat_checkout_refused", { code, http_status: result.value.status });
  if (code === "patient_plan_existing_coverage")
    return reply(
      "Você já tem um plano MobiMedical ativo. Para mudar de plano, entre no portal: " +
        ctx.deps.links.portal,
    );
  return reply(
    "Não consegui gerar o pagamento agora. Responda LINK para tentar de novo." + HUMAN_HINT,
  );
}

async function tryTrialGrant(ctx: Ctx): Promise<boolean> {
  const result = await withNativeSession(ctx, (auth) =>
    ctx.deps.callPortalRpc("eva_patient_clinic_trial_signup_grant", {}, auth),
  );
  if (!result.ok || result.value.error) return false;
  const outcome = asObject(result.value.data)?.outcome;
  return outcome === "GRANTED" || outcome === "EXISTING";
}

async function register(
  ctx: Ctx,
  session: ChatSessionView,
  pinSecret: string,
): Promise<ChatTurnResult> {
  const { deps, conversationId } = ctx;
  const name = firstName(session.fullName);
  const reserved = await rpcObject(deps, "eva_whatsapp_chat_registration_reserve", {
    p_conversation_id: conversationId,
  });
  const outcome = typeof reserved?.outcome === "string" ? reserved.outcome : "UNAVAILABLE";
  if (outcome === "CPF_IN_USE" || outcome === "PHONE_HAS_ACCOUNT") {
    await save(ctx, { cancel: true });
    return reply(
      `Encontrei um cadastro com esses dados. Para sua segurança, entre pelo portal com seu CPF e PIN: ${deps.links.portal}${HUMAN_HINT}`,
    );
  }
  if (
    outcome !== "RESERVED" ||
    typeof reserved?.challengeId !== "string" ||
    typeof reserved.phone !== "string"
  ) {
    deps.log("whatsapp_chat_registration_reserve_refused", { outcome });
    return reply(
      `O cadastro por aqui está indisponível agora. Você pode se cadastrar pelo portal: ${deps.links.portal}`,
    );
  }
  const challengeId = reserved.challengeId;
  const sessionId = typeof reserved.sessionId === "string" ? reserved.sessionId : session.id;
  let userId: string | null = null;
  if (typeof reserved.existingUserId === "string") {
    userId = (await deps.rebindPatientUser({
      userId: reserved.existingUserId,
      challengeId,
      sessionId,
    }))
      ? reserved.existingUserId
      : null;
  } else {
    userId = await deps.createPatientUser({
      phone: reserved.phone,
      fullName:
        typeof reserved.fullName === "string" ? reserved.fullName : (session.fullName ?? ""),
      challengeId,
      sessionId,
    });
  }
  if (!userId) {
    deps.log("whatsapp_chat_registration_user_failed", {});
    return reply(
      "Tive um problema para criar sua conta. Digite o seu PIN de novo para tentar outra vez." +
        HUMAN_HINT,
    );
  }
  const completed = await rpcObject(deps, "eva_whatsapp_chat_registration_complete", {
    p_conversation_id: conversationId,
    p_user_id: userId,
    p_pin_secret: pinSecret,
  });
  if (completed?.outcome !== "COMPLETED") {
    deps.log("whatsapp_chat_registration_complete_refused", {
      outcome: typeof completed?.outcome === "string" ? completed.outcome : "error",
    });
    return reply(
      "Tive um problema para concluir seu cadastro. Digite o seu PIN de novo para tentar outra vez." +
        HUMAN_HINT,
    );
  }
  // A dependent registering from their own WhatsApp takes their place in the holder's plan
  // through the portal's own RPC (the plan slot is found by the CPF).
  const dependent = await tryClaimDependentSlot(ctx).catch(() => false);
  const trial = dependent ? false : await tryTrialGrant(ctx).catch(() => false);
  const welcome = [
    `Pronto${name ? `, ${name}` : ""}! Sua conta MobiMedical foi criada.`,
    `Você também pode entrar no portal com seu CPF e o PIN que acabou de criar: ${deps.links.portal}`,
    dependent
      ? "Você já está no plano do titular e pode ser atendido(a) por este número quando precisar."
      : "",
    trial ? "Sua primeira consulta é grátis: quando quiser, é só pedir aqui ou no portal." : "",
  ]
    .filter(Boolean)
    .join("\n");
  if (dependent) {
    await save(ctx, { flow: "MENU", step: "MENU", returnStep: "" });
    return reply(welcome);
  }
  const loaded = await rpcObject(deps, "eva_whatsapp_chat_session_load", {
    p_conversation_id: conversationId,
  });
  const fresh = (asObject(loaded?.session) as ChatSessionView | null) ?? session;
  // Plano já escolhido na conversa (OPEN_PLAN_CHECKOUT, flag eva.venda_pix_chat): vai direto à
  // confirmação, com o valor da tabela. Fora da tabela para esta pessoa: o menu de sempre.
  if (fresh.planCode) {
    const preselected = await confirmPlan(ctx, fresh, fresh.planCode, welcome);
    if (preselected) return preselected;
  }
  return showPlans(ctx, fresh, welcome);
}

async function tryClaimDependentSlot(ctx: Ctx): Promise<boolean> {
  const result = await withNativeSession(ctx, (auth) =>
    ctx.deps.callPortalRpc("eva_patient_plan_claim_dependent", {}, auth),
  );
  if (!result.ok || result.value.error) return false;
  const value = asObject(result.value.data);
  return value?.claimed === true || value?.outcome === "CLAIMED";
}

export const CODE_DELIVERY_FAILED =
  "Não consegui enviar o código para o WhatsApp cadastrado agora. Digite o PIN de 4 números da sua conta, fale com a gente pelo número cadastrado ou responda ATENDENTE para falar com uma pessoa.";

/** "Esqueci o PIN": quem esqueceu não tem PIN para digitar (E3 do escopo, 29/10). */
export const CODE_DELIVERY_FAILED_FORGOT_PIN =
  "Não consegui enviar o código para o WhatsApp cadastrado agora. Tente de novo em alguns minutos respondendo ESQUECI O PIN, fale com a gente pelo número cadastrado ou responda ATENDENTE para falar com uma pessoa.";

/** Pediu código porque esqueceu o PIN (e não só "CÓDIGO" no lugar do PIN). */
const forgotPinWords = (a: string) => /\b(esqueci|redefinir|trocar|novo)\b/.test(a);

const SAFE_NUMBER_LEAD = "Este é o seu número cadastrado, então não preciso de código.";

/**
 * "Esqueci o PIN". From the registered WhatsApp (the safe number, owner's rule) the new PIN
 * is created right away; from another number a code goes to the registered WhatsApp first.
 */
async function startPinReset(ctx: Ctx, session: ChatSessionView | null): Promise<ChatTurnResult> {
  if (!session || session.status !== "ACTIVE" || !session.registered) {
    if (!ctx.phoneHasAccount)
      return reply(
        "Não encontrei uma conta MobiMedical com este celular. Para criar uma, é só me pedir o cadastro.",
      );
    const created = await save(ctx, {
      flow: "PIN_RESET",
      step: "PIN_NEW",
      returnStep: "",
      useExistingAccount: true,
      invalidCount: 0,
    });
    if (!created.session) return unavailable();
    return reply(`${SAFE_NUMBER_LEAD}\n\n${promptFor("PIN_NEW", created.session, ctx.deps.links)}`);
  }
  if (session.holderPhone)
    return goTo(
      ctx,
      session,
      "PIN_NEW",
      { flow: "PIN_RESET", returnStep: "", clearPinPending: true },
      SAFE_NUMBER_LEAD,
    );
  return sendCodeToRegisteredNumber(ctx, session);
}

/** Another number: the code goes to the registered WhatsApp and is typed here. */
async function sendCodeToRegisteredNumber(
  ctx: Ctx,
  session: ChatSessionView,
): Promise<ChatTurnResult> {
  // The step the person was in before this turn (saved below as OTP_VERIFY).
  const typingPin = session.step === "PIN_VERIFY" && !forgotPinWords(ctx.answer);
  const issued = await rpcObject(ctx.deps, "eva_whatsapp_chat_otp_issue", {
    p_conversation_id: ctx.conversationId,
  });
  if (issued?.outcome === "HOLDER_PHONE")
    return goTo(ctx, session, "PIN_NEW", { flow: "PIN_RESET", returnStep: "" }, SAFE_NUMBER_LEAD);
  if (issued?.outcome === "RATE_LIMITED")
    return reply("Você já pediu vários códigos. Tente de novo daqui a uma hora." + HUMAN_HINT);
  if (
    issued?.outcome !== "ISSUED" ||
    typeof issued.code !== "string" ||
    !/^\d{6}$/.test(issued.code) ||
    typeof issued.destination !== "string" ||
    !/^\+\d{12,15}$/.test(issued.destination)
  )
    return unavailable();
  const hint = typeof issued.destinationHint === "string" ? issued.destinationHint : "";
  const returnStep =
    session.flow === "PIN_VERIFY"
      ? session.returnStep
      : session.flow === "PIN_RESET"
        ? session.returnStep
        : null;
  await save(ctx, {
    flow: "PIN_RESET",
    step: "OTP_VERIFY",
    returnStep: returnStep ?? "",
    invalidCount: 0,
  });
  return {
    kind: "reply",
    deliveryFailure: {
      text: typingPin ? CODE_DELIVERY_FAILED : CODE_DELIVERY_FAILED_FORGOT_PIN,
      restore: {
        flow: session.flow,
        step: session.step,
        returnStep: session.returnStep ?? "",
        invalidCount: 0,
      },
    },
    messages: [
      {
        text: `Seu código MobiMedical é ${issued.code}. Ele vale por 10 minutos. Não compartilhe com ninguém. Se não foi você que pediu, ignore esta mensagem.`,
        auditContent: "[código de verificação enviado ao WhatsApp cadastrado]",
        destination: issued.destination,
      },
      {
        text: `Enviei um código de 6 números para o WhatsApp cadastrado${hint ? ` (final ${hint})` : ""}. Digite o código aqui.`,
      },
    ],
    handoff: false,
  };
}

// ── Troca de número pelo WhatsApp cadastrado (flag eva.troca_numero_otp_duplo) ──────────────
// Só da conversa do número seguro: o PIN antes (se a conta tiver PIN), o número novo, um código
// ao número novo digitado AQUI, e o aviso aos dois números. Flag desligada: "pass", como hoje.
const PHONE_CHANGE_TRANSACTIONAL = { reason: "troca_numero", origin: "sistema" } as const;

const PHONE_CHANGE_REFUSAL: Record<string, string> = {
  NOT_SAFE_PHONE:
    "Por segurança, a troca de número só pode ser feita pelo WhatsApp cadastrado ou pelo portal ({portal}), em Minha conta.",
  SAME_PHONE: "Esse já é o número cadastrado. Envie o número novo, com DDD.",
  PHONE_IN_USE:
    "Não foi possível usar este número. Confira o número ou responda ATENDENTE para falar com uma pessoa.",
  PIN_RECENT:
    "Por segurança, o número só pode ser trocado 24 horas depois de criar ou trocar o PIN. Tente de novo amanhã ou responda ATENDENTE para falar com uma pessoa.",
  RATE_LIMITED: "Você já pediu vários códigos. Tente de novo daqui a uma hora.",
  NO_SAFE_PHONE:
    "Sua conta ainda não tem um número confirmado. Entre no portal ({portal}) para confirmar o seu WhatsApp.",
};

function phoneChangeRefusal(outcome: string, links: ChatDeps["links"]) {
  const text = PHONE_CHANGE_REFUSAL[outcome];
  return text ? text.replace("{portal}", links.portal) : null;
}

/** Mobile number typed in the chat (or sealed as a CPF by chance: 11 digits). */
function typedMobile(ctx: Ctx): string | null {
  const raw = ctx.sealed?.kind === "CPF" ? ctx.sealed.value : ctx.sealed ? "" : ctx.text;
  const digits = onlyDigits(raw);
  return /^(55)?[1-9][0-9]9?[0-9]{8}$/.test(digits) ? digits : null;
}

async function startPhoneChange(
  ctx: Ctx,
  session: ChatSessionView | null,
  linked = false,
): Promise<ChatTurnResult | null> {
  const probe = await rpcObject(ctx.deps, "eva_phone_change_chat_start", {
    p_conversation_id: ctx.conversationId,
    p_new_phone: "",
  });
  const outcome = typeof probe?.outcome === "string" ? probe.outcome : "UNAVAILABLE";
  if (outcome === "DISABLED") return null;
  if (outcome === "NO_SESSION" || !session) {
    if (linked) return unavailable();
    if (!ctx.phoneHasAccount) return null;
    const created = await save(ctx, {
      flow: "PHONE_CHANGE",
      step: "PHONE_CHANGE_NEW",
      returnStep: "",
      useExistingAccount: true,
      invalidCount: 0,
    });
    if (!created.session) return unavailable();
    return startPhoneChange(ctx, created.session, true);
  }
  const refusal = phoneChangeRefusal(outcome, ctx.deps.links);
  if (refusal) {
    await save(ctx, { flow: "MENU", step: "MENU", returnStep: "" });
    return reply(refusal + HUMAN_HINT);
  }
  if (outcome === "PIN_REQUIRED")
    return goTo(ctx, session, "PHONE_CHANGE_PIN", { flow: "PHONE_CHANGE", returnStep: "" });
  if (outcome === "PHONE_INVALID")
    return goTo(ctx, session, "PHONE_CHANGE_NEW", { flow: "PHONE_CHANGE", returnStep: "" });
  return unavailable();
}

async function phoneChangeStep(ctx: Ctx, session: ChatSessionView): Promise<ChatTurnResult> {
  const { deps, sealed } = ctx;
  if (session.step === "PHONE_CHANGE_PIN") {
    const secret = await readPinSecret(ctx);
    if (!secret)
      return invalid(ctx, session, "Digite os 4 números do PIN da sua conta para trocar o número.");
    const verified = await rpcObject(deps, "eva_whatsapp_chat_pin_verify", {
      p_conversation_id: ctx.conversationId,
      p_pin_secret: secret,
    });
    if (verified?.outcome === "OK")
      return goTo(ctx, session, "PHONE_CHANGE_NEW", {}, "PIN confirmado.");
    if (verified?.outcome === "WRONG") {
      const remaining = Number(verified.remaining) || 0;
      return reply(
        `PIN incorreto. Você ainda tem ${remaining} ${remaining === 1 ? "tentativa" : "tentativas"}. Se não lembrar, responda ESQUECI O PIN.`,
      );
    }
    if (verified?.outcome === "LOCKED" || verified?.outcome === "NO_PIN") {
      await save(ctx, { flow: "MENU", step: "MENU", returnStep: "" });
      return reply(
        "Por segurança, o PIN desta conta está bloqueado. Responda ESQUECI O PIN para criar um novo e depois peça a troca de número de novo.",
      );
    }
    return unavailable();
  }
  if (session.step === "PHONE_CHANGE_NEW") {
    const phone = typedMobile(ctx);
    if (!phone)
      return invalid(
        ctx,
        session,
        "Envie o número novo de celular com DDD, por exemplo 11 91234-5678.",
      );
    const issued = await rpcObject(deps, "eva_phone_change_chat_start", {
      p_conversation_id: ctx.conversationId,
      p_new_phone: phone,
    });
    const outcome = typeof issued?.outcome === "string" ? issued.outcome : "UNAVAILABLE";
    if (outcome === "PHONE_INVALID")
      return invalid(
        ctx,
        session,
        "Esse número não parece um celular. Envie com DDD, por exemplo 11 91234-5678.",
      );
    if (outcome === "PIN_REQUIRED") return goTo(ctx, session, "PHONE_CHANGE_PIN");
    if (outcome === "SAME_PHONE" || outcome === "PHONE_IN_USE")
      return invalid(ctx, session, phoneChangeRefusal(outcome, deps.links) ?? "");
    const refusal = phoneChangeRefusal(outcome, deps.links);
    if (refusal || outcome === "DISABLED") {
      await save(ctx, { flow: "MENU", step: "MENU", returnStep: "" });
      return refusal ? reply(refusal + HUMAN_HINT) : unavailable();
    }
    if (
      outcome !== "ISSUED" ||
      typeof issued?.code !== "string" ||
      !/^\d{6}$/.test(issued.code) ||
      typeof issued.destination !== "string" ||
      !/^\+\d{12,15}$/.test(issued.destination)
    )
      return unavailable();
    const hint = typeof issued.destinationHint === "string" ? issued.destinationHint : "";
    const saved = await save(ctx, { step: "PHONE_CHANGE_OTP", invalidCount: 0 });
    if (!saved.session) return unavailable();
    return {
      kind: "reply",
      deliveryFailure: {
        text: "Não consegui enviar o código para o número novo agora. Confira o número e envie de novo, ou responda ATENDENTE para falar com uma pessoa.",
        restore: {
          flow: "PHONE_CHANGE",
          step: "PHONE_CHANGE_NEW",
          returnStep: "",
          invalidCount: 0,
        },
      },
      messages: [
        {
          text: `Seu código MobiMedical para trocar o número da sua conta é ${issued.code}. Ele vale por 10 minutos. Digite-o na conversa do seu número atual. Não compartilhe com ninguém. Se não foi você que pediu, ignore esta mensagem.`,
          auditContent: "[código de troca de número enviado ao número novo]",
          destination: issued.destination,
          transactional: PHONE_CHANGE_TRANSACTIONAL,
        },
        {
          text: `Enviei um código de 6 números para o número novo${hint ? ` (final ${hint})` : ""}. Digite o código aqui.`,
        },
      ],
      handoff: false,
    };
  }
  // PHONE_CHANGE_OTP
  const code = sealed?.kind === "OTP" ? sealed.value : null;
  if (!code || !/^\d{6}$/.test(code))
    return invalid(ctx, session, "Digite o código de 6 números que chegou no número novo.");
  const verified = await rpcObject(deps, "eva_phone_change_chat_verify", {
    p_conversation_id: ctx.conversationId,
    p_code: code,
  });
  if (verified?.outcome === "WRONG") return reply("Código incorreto. Confira e digite de novo.");
  if (verified?.outcome !== "OK" || typeof verified.destination !== "string") {
    await save(ctx, { flow: "MENU", step: "MENU", returnStep: "" });
    return verified?.outcome === "PHONE_IN_USE"
      ? reply((phoneChangeRefusal("PHONE_IN_USE", deps.links) ?? "") + HUMAN_HINT)
      : reply("O código expirou ou foi bloqueado. Para tentar de novo, responda TROCAR NÚMERO.");
  }
  await save(ctx, { flow: "MENU", step: "MENU", returnStep: "" });
  const oldHint = typeof verified.oldHint === "string" ? verified.oldHint : "";
  const newHint = typeof verified.newHint === "string" ? verified.newHint : "";
  return {
    kind: "reply",
    messages: [
      {
        text: `Pronto! O número da sua conta MobiMedical agora é o final ${newHint}. Este número (final ${oldHint}) deixou de ser o cadastrado. Por segurança, os outros aparelhos conectados ao portal foram desconectados. Se não foi você, responda ATENDENTE agora.`,
      },
      {
        text: `MobiMedical: este número (final ${newHint}) agora é o WhatsApp cadastrado da sua conta. O número anterior (final ${oldHint}) foi avisado. Se não foi você, fale com a gente por aqui.`,
        auditContent: "[aviso de troca de número enviado ao número novo]",
        destination: verified.destination,
        transactional: PHONE_CHANGE_TRANSACTIONAL,
      },
    ],
    handoff: false,
  };
}

const afterPinHooks = new Map<string, (ctx: Ctx) => Promise<ChatTurnResult>>();

/** Lets another flow (consulta) continue after the PIN of the returnStep is confirmed. */
export function registerAfterPinHook(
  returnStep: string,
  run: (ctx: Ctx) => Promise<ChatTurnResult>,
) {
  afterPinHooks.set(returnStep, run);
}

async function afterPinVerified(
  ctx: Ctx,
  session: ChatSessionView,
  returnStep: string | null,
): Promise<ChatTurnResult> {
  if (returnStep === "PLAN_CONFIRM") {
    const saved = await save(ctx, { flow: "CHECKOUT", step: "PLAN_CONFIRM", returnStep: "" });
    if (!saved.session) return unavailable();
    return checkout(ctx, saved.session);
  }
  if (returnStep === "PLAN_CHOOSE") return showPlans(ctx, session, "PIN confirmado.");
  const hook = returnStep ? afterPinHooks.get(returnStep) : undefined;
  if (hook) {
    await save(ctx, { flow: "MENU", step: "MENU", returnStep: "" });
    return hook(ctx);
  }
  await save(ctx, { flow: "MENU", step: "MENU", returnStep: "" });
  return reply("PIN confirmado. Em que posso ajudar?");
}

/** A PIN typed in a PIN step: 4 digits, not trivial, turned into the portal's PIN secret. */
async function readNewPin(
  ctx: Ctx,
  session: ChatSessionView,
): Promise<{ secret: string } | ChatTurnResult> {
  const pin = ctx.sealed?.kind === "PIN" ? ctx.sealed.value : null;
  if (!pin || !/^\d{4}$/.test(pin))
    return invalid(ctx, session, "O PIN precisa ter exatamente 4 números.");
  if (isTrivialPin(pin))
    return invalid(
      ctx,
      session,
      "Esse PIN é fácil de adivinhar. Escolha outro, sem sequência, ano ou números repetidos.",
    );
  const secret = await ctx.deps.pinSecret(pin);
  if (!secret) {
    ctx.deps.log("whatsapp_chat_pin_secret_unavailable", {});
    return unavailable();
  }
  return { secret };
}

async function readPinSecret(ctx: Ctx): Promise<string | null> {
  const pin = ctx.sealed?.kind === "PIN" ? ctx.sealed.value : null;
  return pin && /^\d{4}$/.test(pin) ? ctx.deps.pinSecret(pin) : null;
}

async function handleStep(ctx: Ctx, session: ChatSessionView): Promise<ChatTurnResult> {
  const { answer, sealed, deps } = ctx;
  const step = session.step;

  if (isCancel(answer) && session.flow !== "MENU") {
    await save(ctx, { cancel: true });
    return reply(
      "Tudo bem, parei por aqui. Os dados que você enviou nesta etapa foram apagados. Se quiser recomeçar, é só pedir.",
    );
  }
  if (isHuman(answer)) {
    await save(ctx, { status: "HUMAN" });
    return {
      kind: "reply",
      messages: [{ text: "Certo, vou chamar um atendente para continuar com você." }],
      handoff: true,
    };
  }
  if (isBack(answer) && PREVIOUS_STEP[step]) {
    const back = PREVIOUS_STEP[step];
    const patch: Record<string, unknown> = {
      clearPinPending: back === "PIN_CREATE" || back === "PIN_NEW",
    };
    if (back === "ASK_DEPENDENTS" && step === "DEP_NAME") patch.draftDependent = null;
    if (back === "PLAN_CHOOSE") return showPlans(ctx, session);
    return goTo(ctx, session, back, patch);
  }
  if (isForgotPin(answer) && (session.registered || step === "PIN_VERIFY"))
    return startPinReset(ctx, session);

  if (session.flow === "PHONE_CHANGE" && step.startsWith("PHONE_CHANGE_"))
    return phoneChangeStep(ctx, session);

  const askedQuestion = !sealed && isQuestion(ctx.text, answer);
  const reminder = () =>
    ({
      kind: "llm",
      reminder: `Para continuar: ${promptFor(step, session, deps.links, deps.fidelityNotice === true)}`,
    }) as const;

  switch (step) {
    case "ASK_NAME": {
      const name = sealed ? null : parseFullName(ctx.text);
      if (!name)
        return askedQuestion
          ? reminder()
          : invalid(ctx, session, "Escreva seu nome e sobrenome, por exemplo: Maria da Silva.");
      const saved = await save(ctx, { fullName: name, step: "ASK_BIRTH_DATE", invalidCount: 0 });
      if (saved.errorCode === "whatsapp_chat_name_invalid")
        return invalid(ctx, session, "Escreva seu nome e sobrenome, por exemplo: Maria da Silva.");
      if (!saved.session) return unavailable();
      return reply(promptFor("ASK_BIRTH_DATE", saved.session, deps.links));
    }
    case "ASK_BIRTH_DATE":
    case "DEP_BIRTH_DATE": {
      if (sealed?.kind !== "BIRTH_DATE")
        return askedQuestion
          ? reminder()
          : invalid(ctx, session, "Envie a data no formato dia/mês/ano, por exemplo 25/03/1985.");
      const birth = parseBirthDate(sealed.value);
      if (!birth || birth.age > 120)
        return invalid(
          ctx,
          session,
          "Essa data não parece válida. Envie no formato dia/mês/ano, por exemplo 25/03/1985.",
        );
      if (step === "ASK_BIRTH_DATE") {
        if (birth.age < 18)
          return invalid(
            ctx,
            session,
            "O titular do plano precisa ter 18 anos ou mais. Um responsável pode fazer o cadastro e incluir você como dependente. Se a data estiver errada, envie de novo.",
          );
        // CPF já enviado antes do cadastro (guardado só na sessão, nunca no histórico): não pede de novo.
        const cpfKnown = session.hasCpf === true;
        const nextStep = cpfKnown ? "ASK_DEPENDENTS" : "ASK_CPF";
        const saved = await save(ctx, { birthDate: birth.iso, step: nextStep, invalidCount: 0 });
        if (saved.session && cpfKnown)
          return reply(promptFor("ASK_DEPENDENTS", saved.session, deps.links));
        if (!saved.session)
          return saved.errorCode === "whatsapp_chat_birth_date_invalid"
            ? invalid(ctx, session, "Essa data não parece válida.")
            : unavailable();
        return reply(promptFor("ASK_CPF", saved.session, deps.links));
      }
      const saved = await save(ctx, {
        draftDependent: { name: session.draftDependentName ?? "", birthDate: birth.iso },
        step: "DEP_CPF",
        invalidCount: 0,
      });
      if (!saved.session) return unavailable();
      return reply(promptFor("DEP_CPF", saved.session, deps.links));
    }
    case "ASK_CPF": {
      if (sealed?.kind !== "CPF")
        return askedQuestion
          ? reminder()
          : invalid(ctx, session, "Envie os 11 números do seu CPF.");
      if (!isValidCpf(sealed.value))
        return invalid(ctx, session, "Esse CPF não parece válido. Confira e envie os 11 números.");
      const saved = await save(ctx, {
        cpf: onlyDigits(sealed.value),
        step: "ASK_DEPENDENTS",
        invalidCount: 0,
      });
      if (saved.errorCode === "whatsapp_chat_cpf_invalid")
        return invalid(ctx, session, "Esse CPF não parece válido. Confira e envie os 11 números.");
      if (saved.errorCode === "whatsapp_chat_cpf_rate_limited")
        return reply(
          "Por segurança, não consigo conferir mais CPFs nesta conversa hoje. Um atendente pode continuar com você: responda ATENDENTE.",
        );
      if (!saved.session) return unavailable();
      if (saved.cpfStatus === "SAME_PHONE_ACCOUNT") {
        await save(ctx, { clearDraft: true });
        return showPlans(
          ctx,
          saved.session,
          "Você já tem cadastro na MobiMedical com este celular. Vamos direto para o plano.",
        );
      }
      if (saved.cpfStatus === "FIRST_ACCESS") {
        // CPF on record without a patient login yet (staff identity, or a patient whose
        // phone was never confirmed): only the portal first access confirms the number on
        // record, so the chat never asks for a PIN or a code it cannot send.
        await save(ctx, { clearDraft: true, flow: "MENU", step: "MENU", returnStep: "" });
        return reply(
          `Esse CPF já tem cadastro na MobiMedical, mas o seu acesso de paciente ainda não foi ativado. Leva 1 minuto: entre em ${deps.links.portal}, toque em "Login ou me cadastrar" e informe seu CPF. O código chega no WhatsApp do seu cadastro. Depois é só voltar aqui.${HUMAN_HINT}`,
        );
      }
      if (saved.cpfStatus === "OTHER_ACCOUNT") {
        await save(ctx, {
          clearDraft: true,
          flow: "PIN_VERIFY",
          step: "PIN_VERIFY",
          returnStep: "PLAN_CHOOSE",
        });
        return reply(
          "Esse CPF já tem cadastro na MobiMedical.",
          promptFor("PIN_VERIFY", saved.session, deps.links),
        );
      }
      return reply(promptFor("ASK_DEPENDENTS", saved.session, deps.links));
    }
    case "ASK_DEPENDENTS": {
      if (isNo(answer) || session.dependents.length >= 4) return goTo(ctx, session, "ASK_CONSENT");
      if (isYes(answer)) return goTo(ctx, session, "DEP_NAME");
      return askedQuestion
        ? reminder()
        : invalid(ctx, session, "Responda SIM para incluir um dependente ou NÃO para seguir.");
    }
    case "DEP_NAME": {
      const name = sealed ? null : parseFullName(ctx.text);
      if (!name)
        return askedQuestion
          ? reminder()
          : invalid(ctx, session, "Escreva o nome e o sobrenome do dependente.");
      return goTo(ctx, session, "DEP_BIRTH_DATE", { draftDependent: { name } });
    }
    case "DEP_CPF": {
      if (sealed?.kind !== "CPF")
        return askedQuestion
          ? reminder()
          : invalid(ctx, session, "Envie os 11 números do CPF do dependente.");
      if (!isValidCpf(sealed.value))
        return invalid(ctx, session, "Esse CPF não parece válido. Confira e envie os 11 números.");
      const saved = await save(ctx, {
        draftDependentCpf: onlyDigits(sealed.value),
        step: "DEP_PHONE",
        invalidCount: 0,
      });
      if (saved.errorCode === "whatsapp_chat_dependent_duplicate")
        return invalid(
          ctx,
          session,
          "Esse CPF já está neste cadastro (titular ou outro dependente). Envie o CPF do dependente.",
        );
      if (saved.errorCode === "whatsapp_chat_dependent_limit")
        return goTo(ctx, session, "ASK_CONSENT", {}, "O plano aceita até 4 dependentes.");
      if (saved.errorCode === "whatsapp_chat_cpf_invalid")
        return invalid(ctx, session, "Esse CPF não parece válido. Confira e envie os 11 números.");
      if (!saved.session) return unavailable();
      return reply(promptFor("DEP_PHONE", saved.session, deps.links));
    }
    case "DEP_PHONE": {
      // Every dependent has a mobile phone (owner's rule); a minor without one uses the holder's.
      const same = /^(o )?(meu|mesmo|igual)\b|^(usa|use|pode usar) o meu\b/.test(answer);
      const typed = sealed?.kind === "CPF" ? sealed.value : onlyDigits(ctx.text);
      if (!same && typed.length < 10)
        return askedQuestion
          ? reminder()
          : invalid(
              ctx,
              session,
              "Envie o celular do dependente com DDD, por exemplo 11 98765-4321. Se for menor sem celular, responda MEU.",
            );
      const dependent = session.draftDependentName ?? "Dependente";
      const saved = await save(ctx, {
        addDependent: { phone: same ? "SAME" : typed },
        step: "ASK_DEPENDENTS",
        invalidCount: 0,
      });
      if (
        saved.errorCode === "patient_dependent_phone_invalid" ||
        saved.errorCode === "patient_dependent_phone_required"
      )
        return invalid(
          ctx,
          session,
          "Confira o celular do dependente: precisa ter DDD e ser um celular (começa com 9). Se for menor sem celular, responda MEU.",
        );
      if (!saved.session) return unavailable();
      if (saved.session.dependents.length >= 4)
        return goTo(ctx, saved.session, "ASK_CONSENT", {}, `${dependent} incluído(a).`);
      return reply(`${dependent} incluído(a). Quer incluir mais alguém? Responda SIM ou NÃO.`);
    }
    case "ASK_CONSENT": {
      if (isAuthorize(answer)) {
        const sha = await deps.sha256Hex(consentText(deps.links, deps.fidelityNotice === true));
        return goTo(ctx, session, "PIN_CREATE", { consentTextSha256: sha }, "Obrigada!");
      }
      if (isNo(answer)) {
        await save(ctx, { cancel: true });
        return reply(
          "Tudo bem, não vou criar sua conta. Os dados que você enviou aqui foram apagados. Se mudar de ideia, é só me chamar.",
        );
      }
      return askedQuestion
        ? reminder()
        : invalid(
            ctx,
            session,
            "Para seguir, responda AUTORIZO. Se não quiser continuar, responda CANCELAR.",
          );
    }
    case "PIN_CREATE":
    case "PIN_NEW": {
      if (!sealed && askedQuestion) return reminder();
      const read = await readNewPin(ctx, session);
      if ("kind" in read) return read;
      return goTo(ctx, session, step === "PIN_CREATE" ? "PIN_CONFIRM" : "PIN_NEW_CONFIRM", {
        pinPendingSecret: read.secret,
      });
    }
    case "PIN_CONFIRM":
    case "PIN_NEW_CONFIRM": {
      const secret = await readPinSecret(ctx);
      if (!secret)
        return askedQuestion
          ? reminder()
          : invalid(ctx, session, "Digite os 4 números do PIN para confirmar.");
      const { data: matches } = await deps.rpc("eva_whatsapp_chat_pin_pending_matches", {
        p_conversation_id: ctx.conversationId,
        p_pin_secret: secret,
      });
      if (matches !== true)
        return goTo(
          ctx,
          session,
          step === "PIN_CONFIRM" ? "PIN_CREATE" : "PIN_NEW",
          { clearPinPending: true },
          "Os PINs não conferem. Vamos de novo.",
        );
      if (step === "PIN_CONFIRM") return register(ctx, session, secret);
      const reset = await rpcObject(deps, "eva_whatsapp_chat_pin_reset", {
        p_conversation_id: ctx.conversationId,
        p_pin_secret: secret,
      });
      if (reset?.outcome !== "OK") return startPinReset(ctx, session);
      const lead = "PIN alterado! Por segurança, as sessões abertas no portal foram encerradas.";
      if (session.returnStep === "PLAN_CONFIRM" || session.returnStep === "PLAN_CHOOSE") {
        const result = await afterPinVerified(ctx, session, session.returnStep);
        return result.kind === "reply"
          ? { ...result, messages: [{ text: lead }, ...result.messages] }
          : result;
      }
      await save(ctx, { flow: "MENU", step: "MENU", returnStep: "" });
      return reply(`${lead} Em que posso ajudar?`);
    }
    case "PIN_VERIFY": {
      const secret = await readPinSecret(ctx);
      if (!secret)
        return askedQuestion
          ? reminder()
          : invalid(
              ctx,
              session,
              "Digite os 4 números do PIN da sua conta, ou responda CÓDIGO para receber um código no WhatsApp cadastrado.",
            );
      const verified = await rpcObject(deps, "eva_whatsapp_chat_pin_verify", {
        p_conversation_id: ctx.conversationId,
        p_pin_secret: secret,
      });
      if (verified?.outcome === "OK") return afterPinVerified(ctx, session, session.returnStep);
      if (verified?.outcome === "WRONG") {
        const remaining = Number(verified.remaining) || 0;
        return reply(
          `PIN incorreto. Você ainda tem ${remaining} ${remaining === 1 ? "tentativa" : "tentativas"}. Se não lembrar, responda CÓDIGO.`,
        );
      }
      if (verified?.outcome === "LOCKED" || verified?.outcome === "NO_PIN")
        return reply(
          "Por segurança, o PIN desta conta está bloqueado. Responda CÓDIGO para receber um código no WhatsApp cadastrado, ou fale com a gente pelo número cadastrado para criar um PIN novo.",
        );
      return unavailable();
    }
    case "OTP_VERIFY": {
      const code = sealed?.kind === "OTP" ? sealed.value : null;
      if (!code || !/^\d{6}$/.test(code))
        return askedQuestion
          ? reminder()
          : invalid(
              ctx,
              session,
              "Digite o código de 6 números. Para receber outro, responda CÓDIGO.",
            );
      const verified = await rpcObject(deps, "eva_whatsapp_chat_otp_verify", {
        p_conversation_id: ctx.conversationId,
        p_code: code,
      });
      if (verified?.outcome === "OK") {
        // The code verifies like the PIN: a pending action goes on; otherwise a new PIN.
        if (session.returnStep === "PLAN_CONFIRM" || session.returnStep === "PLAN_CHOOSE")
          return afterPinVerified(ctx, session, session.returnStep);
        return goTo(ctx, session, "PIN_NEW", {}, "Código confirmado.");
      }
      if (verified?.outcome === "WRONG")
        return reply("Código incorreto. Confira e digite de novo.");
      return reply("O código expirou ou foi bloqueado. Responda CÓDIGO para receber outro.");
    }
    case "REGISTERED":
    case "PLAN_CHOOSE": {
      const options = await planOptions(ctx, session.dependents.length);
      if (/\b(empresa|cnpj|empresarial|funcionarios|colaboradores)\b/.test(answer))
        return goTo(ctx, session, "B2B_LIVES");
      const choice = Number(answer.match(/^\d{1,2}$/)?.[0] ?? NaN);
      const byName = options.find((plan) => normalizeAnswer(PLAN_LABELS[plan.planCode]) === answer);
      const plan = byName ?? (Number.isInteger(choice) ? options[choice - 1] : undefined);
      if (!plan) {
        if (askedQuestion)
          return {
            kind: "llm",
            reminder: "Para continuar, escolha o plano respondendo com o número.",
          };
        return options.length ? invalid(ctx, session, planMenu(options)) : showPlans(ctx, session);
      }
      const saved = await save(ctx, {
        planCode: plan.planCode,
        step: "PLAN_CONFIRM",
        invalidCount: 0,
      });
      if (!saved.session) return unavailable();
      const names = saved.session.dependents.map((dependent) => dependent.name);
      return reply(
        `Plano ${PLAN_LABELS[plan.planCode]}: ${formatCents(plan.amountCents)} por mês.${names.length ? ` Dependentes: ${names.join(", ")}.` : ""}`,
        promptFor("PLAN_CONFIRM", saved.session, deps.links),
      );
    }
    case "B2B_LIVES": {
      const lives = Number(answer.match(/\d{1,5}/)?.[0] ?? NaN);
      if (!Number.isInteger(lives) || lives < 1)
        return askedQuestion
          ? reminder()
          : invalid(ctx, session, "Responda com o número de pessoas, por exemplo 8.");
      if (lives >= 5) {
        await save(ctx, { status: "HUMAN" });
        return {
          kind: "reply",
          messages: [
            {
              text: "Planos para empresas com 5 ou mais vidas são montados com um consultor. Já chamei um atendente para você.",
            },
          ],
          handoff: true,
        };
      }
      return showPlans(
        ctx,
        session,
        `Planos de empresa com 1 a 4 vidas são contratados pelo portal: ${deps.links.portal}\nSe quiser um plano pessoal, escolha abaixo.`,
      );
    }
    case "PLAN_CONFIRM": {
      if (isNo(answer)) return showPlans(ctx, session);
      if (!isYes(answer))
        return askedQuestion
          ? reminder()
          : invalid(ctx, session, promptFor("PLAN_CONFIRM", session, deps.links));
      if (!session.authorized) {
        await save(ctx, { flow: "PIN_VERIFY", step: "PIN_VERIFY", returnStep: "PLAN_CONFIRM" });
        return reply(promptFor("PIN_VERIFY", session, deps.links));
      }
      return checkout(ctx, session);
    }
    case "AWAITING_PAYMENT": {
      if (session.paid || !isLinkRequest(answer))
        return { kind: "pass", enabled: true, unusedSealedCpf: null };
      if (!session.authorized) {
        await save(ctx, { flow: "PIN_VERIFY", step: "PIN_VERIFY", returnStep: "PLAN_CONFIRM" });
        return reply(promptFor("PIN_VERIFY", session, deps.links));
      }
      return checkout(ctx, session);
    }
    default:
      return {
        kind: "pass",
        enabled: true,
        unusedSealedCpf: sealed?.kind === "CPF" ? sealed.value : null,
      };
  }
}

async function loadTurn(deps: ChatDeps, conversationId: string) {
  const loaded = await rpcObject(deps, "eva_whatsapp_chat_session_load", {
    p_conversation_id: conversationId,
  });
  if (loaded?.enabled !== true) return null;
  return {
    session: (asObject(loaded.session) as ChatSessionView | null) ?? null,
    phoneHasAccount: loaded.phoneHasAccount === true,
  };
}

/**
 * One inbound message. Always consumes the sealed value of this message (read once and
 * deleted), even when no step uses it.
 */
export async function runWhatsAppChatTurn(
  deps: ChatDeps,
  input: { conversationId: string; messageId: string; text: string },
): Promise<ChatTurnResult> {
  const loaded = await loadTurn(deps, input.conversationId);
  if (!loaded) return { kind: "pass", enabled: false, unusedSealedCpf: null };
  const unsealed = await rpcObject(deps, "eva_whatsapp_chat_unseal", {
    p_message_id: input.messageId,
  });
  const sealed: SealedInput | null =
    unsealed && typeof unsealed.kind === "string" && typeof unsealed.value === "string"
      ? { kind: unsealed.kind as SealedInput["kind"], value: unsealed.value }
      : null;
  const ctx: Ctx = {
    deps,
    conversationId: input.conversationId,
    sealed,
    text: input.text,
    answer: normalizeAnswer(input.text),
    phoneHasAccount: loaded.phoneHasAccount,
  };
  const session = loaded.session;
  const inFlow = session?.status === "ACTIVE" && session.flow !== "MENU" && session.step !== "PAID";
  if (!inFlow) {
    // Consulta só leitura: "já tenho cadastro?" / "meu cadastro está ativo?" (sem IA e sem dado sensível).
    if (isAccountQuestion(ctx.answer)) {
      const status = await rpcObject(deps, "eva_whatsapp_chat_account_status", {
        p_conversation_id: input.conversationId,
      });
      const text = accountStatusText(status, deps.links.portal);
      if (text) return reply(text);
    }
    // CPF enviado antes de começar o cadastro: guarda só na sessão (privada) para não pedir de novo.
    if (
      sealed?.kind === "CPF" &&
      isValidCpf(sealed.value) &&
      !loaded.phoneHasAccount &&
      !session?.registered
    ) {
      const kept = await save(ctx, {
        cpf: onlyDigits(sealed.value),
        flow: "MENU",
        step: "MENU",
      });
      // Só um CPF livre fica guardado; CPF de conta existente não deixa a sessão ligada a ela.
      if (kept.cpfStatus && kept.cpfStatus !== "FREE") await save(ctx, { cancel: true });
    }
    if (isForgotPin(ctx.answer) && (session?.registered || loaded.phoneHasAccount))
      return startPinReset(ctx, session);
    if (isPhoneChange(ctx.answer) && (session?.registered || loaded.phoneHasAccount)) {
      const started = await startPhoneChange(ctx, session);
      if (started) return started;
    }
    return {
      kind: "pass",
      enabled: true,
      unusedSealedCpf: sealed?.kind === "CPF" ? sealed.value : null,
    };
  }
  await loadFidelityNotice(deps, input.conversationId);
  return handleStep(ctx, session);
}

/**
 * The AI asked to start the registration (OPEN_EVA_PATIENT_REGISTRATION). Returns the first
 * step of the chat registration, or the plan choice when this phone already has an account.
 */
export async function startWhatsAppChatRegistration(
  deps: ChatDeps,
  conversationId: string,
): Promise<string | null> {
  const loaded = await loadTurn(deps, conversationId);
  if (!loaded) return null;
  const ctx: Ctx = {
    deps,
    conversationId,
    sealed: null,
    text: "",
    answer: "",
    phoneHasAccount: loaded.phoneHasAccount,
  };
  const current = loaded.session;
  if (
    current?.status === "ACTIVE" &&
    current.flow !== "MENU" &&
    current.step !== "PAID" &&
    current.step !== "AWAITING_PAYMENT"
  ) {
    await loadFidelityNotice(deps, conversationId);
    const prompt = promptFor(current.step, current, deps.links, deps.fidelityNotice === true);
    if (prompt) return `Vamos continuar o seu cadastro de onde parou.\n\n${prompt}`;
  }
  if (loaded.phoneHasAccount) {
    const saved = await save(ctx, {
      flow: "CHECKOUT",
      step: "PLAN_CHOOSE",
      useExistingAccount: true,
    });
    if (!saved.session) return null;
    const result = await showPlans(
      ctx,
      saved.session,
      "Você já tem cadastro na MobiMedical com este celular.",
    );
    return result.kind === "reply"
      ? result.messages.map((message) => message.text).join("\n\n")
      : null;
  }
  const saved = await save(ctx, { flow: "REGISTRATION", step: "ASK_NAME", cancel: false });
  if (!saved.session) return null;
  return `Vamos fazer o seu cadastro na MobiMedical por aqui mesmo. Leva uns 2 minutos e seus dados ficam protegidos.\n\n${promptFor("ASK_NAME", saved.session, deps.links)}`;
}

/** Flag eva.venda_pix_chat da empresa da conversa. Erro ou ausência = desligada (fail-closed). */
export async function loadVendaPixChat(deps: ChatDeps, conversationId: string): Promise<boolean> {
  try {
    const result = await deps.rpc("eva_whatsapp_chat_venda_pix", {
      p_conversation_id: conversationId,
    });
    return !result.error && result.data === true;
  } catch {
    return false;
  }
}

/**
 * Instrução do marcador, só no prompt de quem tem eva.venda_pix_chat e o cadastro pelo chat
 * ligados. O texto base do agente (compilePrompt) remete a esta instrução.
 */
export const PLAN_CHECKOUT_PROMPT_ACTIVE =
  "\n\nCHECKOUT DE PLANO PELO CHAT (ATIVO): quando a pessoa (pessoa física ou MEI) já escolheu um plano da tabela e quer contratar, emita OPEN_PLAN_CHECKOUT:plan=<código> em uma linha isolada, no máximo uma vez na resposta, no lugar de OPEN_EVA_PATIENT_REGISTRATION. Códigos aceitos, só estes: INDIVIDUAL (1 pessoa), DUAL (2 pessoas), FAMILY (até 4 pessoas), FAMILY_PLUS_1 (até 5) e FAMILY_PLUS_2 (até 6). Você nunca escreve valor, link nem código PIX: o sistema confirma o plano com o preço da tabela, conduz o cadastro e gera o PIX aqui no chat. Se a pessoa pedir desconto, condição especial, pagar depois (pós-pago) ou um preço diferente da tabela, NÃO emita o marcador: emita TRANSFER_LEAD. Se ela ainda não escolheu o plano, emita OPEN_EVA_PATIENT_REGISTRATION e o sistema mostra os planos.";

/** Planos de tabela que o marcador OPEN_PLAN_CHECKOUT aceita (os mesmos do chat). */
export const PLAN_CHECKOUT_CODES: readonly string[] = Object.keys(PLAN_LABELS);

const PLAN_CHECKOUT_PATTERN = "OPEN_PLAN_CHECKOUT(?::[ \\t]*plan[ \\t]*=[ \\t]*([A-Za-z0-9_+-]*))?";

/** Tira o marcador do texto (linha própria ou no meio da frase); nunca chega ao cliente. */
export function stripPlanCheckoutMarker(text: string): string {
  return text
    .replace(/^[ \t]*OPEN_PLAN_CHECKOUT[^\n]*$/gim, "")
    .replace(new RegExp(PLAN_CHECKOUT_PATTERN, "g"), "")
    .replace(/\n{3,}/g, "\n\n")
    .trim();
}

export type PlanCheckoutMarker = {
  requested: boolean;
  /** Código de tabela válido; null quando o marcador veio sem plano, fora do enum ou ambíguo. */
  planCode: string | null;
  responseWithoutMarker: string;
};

/**
 * OPEN_PLAN_CHECKOUT:plan=<código>. O marcador só escolhe um plano da tabela: nunca define
 * valor, nunca chama o Asaas. Dois planos diferentes na mesma resposta = recusado.
 */
export function parsePlanCheckoutMarker(text: string): PlanCheckoutMarker {
  const found = new Set<string>();
  let requested = false;
  for (const match of text.matchAll(new RegExp(PLAN_CHECKOUT_PATTERN, "g"))) {
    requested = true;
    found.add((match[1] ?? "").toUpperCase());
  }
  const [only] = found;
  const planCode = found.size === 1 && only && PLAN_CHECKOUT_CODES.includes(only) ? only : null;
  return { requested, planCode, responseWithoutMarker: stripPlanCheckoutMarker(text) };
}

const PLAN_STEPS = new Set(["REGISTERED", "PLAN_CHOOSE", "PLAN_CONFIRM"]);

/**
 * A IA pediu o PIX de um plano de tabela (OPEN_PLAN_CHECKOUT, flag eva.venda_pix_chat). Abre
 * ou continua o cadastro guiado da conversa com o plano pré-escolhido; nunca cria sessão nem
 * cobrança nova: com o pagamento já aberto, reenvia o mesmo PIX (mesma chave idempotente).
 * Devolve null quando o cadastro pelo chat está desligado ou o plano não é de tabela.
 */
export async function startWhatsAppChatPlanCheckout(
  deps: ChatDeps,
  conversationId: string,
  planCode: string,
): Promise<string | null> {
  if (!PLAN_CHECKOUT_CODES.includes(planCode)) {
    deps.log("whatsapp_chat_plan_checkout_refused", { reason: "plan_code" });
    return null;
  }
  const loaded = await loadTurn(deps, conversationId);
  if (!loaded) return null;
  const ctx: Ctx = {
    deps,
    conversationId,
    sealed: null,
    text: "",
    answer: "",
    phoneHasAccount: loaded.phoneHasAccount,
  };
  const text = (result: ChatTurnResult | null) =>
    result?.kind === "reply" ? result.messages.map((message) => message.text).join("\n\n") : null;
  const current = loaded.session?.status === "ACTIVE" ? loaded.session : null;
  await loadFidelityNotice(deps, conversationId);

  if (current && (current.paid || current.step === "PAID"))
    return `Seu plano MobiMedical já está ativo. Para mudar de plano, entre no portal: ${deps.links.portal}`;

  if (current?.step === "AWAITING_PAYMENT") {
    // Pagamento já aberto: o mesmo PIX de novo, nunca uma cobrança nova (nem de outro plano).
    deps.log("whatsapp_chat_plan_checkout_replay", {});
    if (!current.authorized) {
      const saved = await save(ctx, {
        flow: "PIN_VERIFY",
        step: "PIN_VERIFY",
        returnStep: "PLAN_CONFIRM",
      });
      if (!saved.session) return null;
      return promptFor("PIN_VERIFY", saved.session, deps.links);
    }
    return text(await checkout(ctx, current));
  }

  if (current?.flow === "CHECKOUT" && PLAN_STEPS.has(current.step))
    return text((await confirmPlan(ctx, current, planCode)) ?? (await showPlans(ctx, current)));

  if (current && current.flow !== "MENU") {
    // Outro passo em andamento (cadastro, PIN): guarda a escolha e continua de onde parou.
    if (current.flow === "REGISTRATION" && !current.registered) await save(ctx, { planCode });
    const prompt = promptFor(current.step, current, deps.links, deps.fidelityNotice === true);
    if (prompt) return `Vamos continuar o seu cadastro de onde parou.\n\n${prompt}`;
  }

  if (loaded.phoneHasAccount) {
    const saved = await save(ctx, {
      flow: "CHECKOUT",
      step: "PLAN_CHOOSE",
      useExistingAccount: true,
    });
    if (!saved.session) return null;
    const lead = "Você já tem cadastro na MobiMedical com este celular.";
    return text(
      (await confirmPlan(ctx, saved.session, planCode, lead)) ??
        (await showPlans(ctx, saved.session, lead)),
    );
  }
  const saved = await save(ctx, {
    flow: "REGISTRATION",
    step: "ASK_NAME",
    cancel: false,
    planCode,
  });
  if (!saved.session) return null;
  return `Vamos fazer o seu cadastro na MobiMedical por aqui mesmo, e no fim eu confirmo o plano ${PLAN_LABELS[planCode]} com você antes do pagamento. Leva uns 2 minutos e seus dados ficam protegidos.\n\n${promptFor("ASK_NAME", saved.session, deps.links)}`;
}

/** Follow-up texts (retomada do passo e boas-vindas depois do pagamento). */
export function followupText(
  kind: "RESUME" | "WELCOME" | "WELCOME_PAID",
  step: string,
  links: ChatDeps["links"],
): string | null {
  if (kind === "WELCOME_PAID")
    return `Pagamento confirmado! Bem-vindo(a) à MobiMedical. Seu acesso está sendo liberado. Para entrar, acesse o portal: ${links.portal}
Por lá você pede consulta com médico quando precisar.`;
  if (kind === "WELCOME")
    return `Pagamento confirmado! Bem-vindo(a) à MobiMedical. Seu plano já está ativo: pelo portal (${links.portal}) ou por aqui você pede consulta com médico quando precisar.`;
  const prompt =
    step === "ASK_CONSENT" ? "Para continuar, responda AUTORIZO." : promptFor(step, null, links);
  if (!prompt) return null;
  return `Oi! Seu cadastro na MobiMedical ficou pela metade. Quer continuar? ${prompt}\n\nSe não quiser, responda CANCELAR.`;
}
