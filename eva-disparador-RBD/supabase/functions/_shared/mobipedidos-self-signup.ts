// Autocadastro do lojista MobiPedidos (plano Free), pelo site do cardápio (Edge
// mobipedidos-self-signup) ou pelo WhatsApp da EVA (process-message). Um backend só:
// public.eva_mobipedidos_signup_* (migrations 20261115000000, 20261115100000 e 20261116000000),
// atrás das flags eva.mobipedidos_self_signup, eva.mobipedidos_self_signup_phone_code (site) e
// eva.mobipedidos_self_signup_whatsapp (chat).
//
// Site (20261116000000, pedido do dono: "vamos usar a confirmacao via otp da eva"):
// - O código de 6 dígitos pelo WhatsApp da EVA é a prova e a trava anti-robô (HMAC, 10 minutos,
//   5 tentativas, 3 envios). O CAPTCHA só vale se estiver configurado.
// - A senha é criada no próprio fluxo, depois do código certo: o código certo devolve um token de
//   uso único (só o hash fica no banco) que troca pela conta e pela loja (setSignupPassword).
// - O login é o número validado: a conta nasce com o e-mail sintético signupLoginEmail(numero),
//   já confirmado. O e-mail digitado fica só no cadastro, como contato não confirmado: não é login,
//   não vincula franquia e nunca toma conta de ninguém (a reserva nem consulta contas por ele).
// - Esqueci a senha: código pelo WhatsApp para o número da conta e senha nova (issueRecoveryCode,
//   verifyRecoveryCode, setRecoveryPassword). Número sem conta recebe a mesma resposta.
// - Sem CAPTCHA, o chip tem teto global de códigos por hora (codesHourlyLimit), além dos 6 por
//   número em 24 h.
// Chat (WhatsApp da EVA): a conversa prova o número; a conta nasce por convite (inviteUserByEmail),
// a senha pelo link do e-mail e a loja em completeSelfSignup, com o e-mail confirmado.
// - Nenhum link de acesso vai ao WhatsApp: o chat só diz que o link foi para o e-mail.
// - E-mail que já tem conta não vira dono de loja; a resposta não diz se o e-mail existe.
// - Os mesmos limites (origem, número, CNPJ e e-mail) valem no site e no chat: no chat o
//   marcador pode ser ditado pelo cliente (injeção de prompt).
//
// Arquivo sem imports remotos para os testes rodarem sem rede.
import { normalizeCnpj, validCnpj } from "./gestor/cnpj.ts";

/** Endereço do painel do lojista (mesmo de src/lib/eva/vender/onboarding-script.ts). */
export const MOBIPEDIDOS_WEB_ORIGIN = "https://pedidos.yattatecnologia.com";
export const MOBIPEDIDOS_SIGNUP_MARKER = "OPEN_MOBIPEDIDOS_SIGNUP";
/** O convite leva a criar a senha; depois a pessoa entra e a loja nasce. */
export const SIGNUP_INVITE_REDIRECT = `${MOBIPEDIDOS_WEB_ORIGIN}/reset-password`;
export const SIGNUP_CODE_PATTERN = /^\d{6}$/;
/** Token de uso único entre o código certo e a senha (32 bytes em hex). */
export const SIGNUP_SETUP_TOKEN_PATTERN = /^[0-9a-f]{64}$/;
/** Domínio do e-mail de login sintético (igual a private.eva_mobipedidos_signup_login_email). */
export const SIGNUP_LOGIN_EMAIL_DOMAIN = "login.pedidos.yattatecnologia.com";

export type SignupChannel = "SITE" | "WHATSAPP";

export type SelfSignupInput = {
  channel: SignupChannel;
  storeName: string;
  cnpj: string;
  email: string;
  ownerName: string | null;
  legalName: string | null;
  /** Obrigatório nos dois canais (no chat é o número da conversa). */
  phone: string;
  empresaId: string | null;
  conversationId: string | null;
  consent: Record<string, unknown>;
};

export type SelfSignupOutcome =
  | { status: "EMAIL_SENT" }
  | { status: "CODE_SENT"; signupId: string }
  | {
      status: "DISABLED" | "DUPLICATE" | "RATE_LIMITED" | "EMAIL_IN_USE" | "FAILED" | "NO_ROUTE";
    };

export type VerifyOutcome =
  | { status: "VERIFIED"; setupToken: string }
  | { status: "INVALID"; remaining: number }
  | { status: "EXPIRED" | "LOCKED" | "FAILED" };

export type PasswordOutcome =
  | { status: "PROVISIONED"; storeSlug: string | null; loginEmail: string }
  | { status: "WEAK_PASSWORD" | "INVALID" | "PHONE_IN_USE" | "FAILED" };

export type RecoveryOutcome =
  | { status: "CODE_SENT"; recoveryId: string }
  | { status: "RATE_LIMITED" | "DISABLED" | "NO_ROUTE" | "INVALID" | "FAILED" };

export type RecoveryPasswordOutcome =
  | { status: "DONE"; loginEmail: string }
  | { status: "WEAK_PASSWORD" | "INVALID" | "FAILED" };

export type CompleteOutcome =
  | { status: "PROVISIONED"; storeSlug: string | null }
  | { status: "NOT_CONFIRMED" | "NOT_SIGNUP" | "FAILED" };

export type RateLimitKey = { scope: string; value: string; limit: number; windowSeconds: number };

export type SelfSignupDependencies = {
  rpc(fn: string, args: Record<string, unknown>): PromiseLike<{ data: unknown; error: unknown }>;
  sha256Hex(value: string): Promise<string>;
  /** Convite por e-mail com a marca do cadastro. emailInUse quando o e-mail já tem conta. */
  inviteUser(input: {
    email: string;
    name: string;
    signupId: string;
  }): Promise<{ userId: string | null; emailInUse: boolean }>;
  /** Convite de novo para quem ainda não confirmou. */
  resendInvite(email: string): Promise<boolean>;
  deleteUser(userId: string): Promise<void>;
  /**
   * Site: cria a conta de login (e-mail sintético já confirmado, senha e a marca do cadastro).
   * exists quando o e-mail de login (o número) já tem conta.
   */
  createLoginUser?(input: {
    loginEmail: string;
    password: string;
    name: string;
    signupId: string;
  }): Promise<{ userId: string | null; exists: boolean }>;
  /** Esqueci a senha: troca a senha da conta do número. true só com a senha trocada. */
  updateLoginPassword?(userId: string, password: string): Promise<boolean>;
  /** Chip separado para o código (MOBIPEDIDOS_SIGNUP_OTP_DEVICE); null usa a rota de OTP da EVA. */
  otpDeviceId?: string | null;
  /** Teto global de códigos por hora no chip (MOBIPEDIDOS_SIGNUP_CODES_HOURLY_LIMIT). */
  codesHourlyLimit?: number;
  /** Token de uso único entre o código certo e a senha; troca nos testes. */
  generateSetupToken?(): string;
  /** HMAC do código amarrado ao cadastro; null sem pepper (falha fechada). */
  codeDigest(signupId: string, code: string): Promise<string | null>;
  /** Manda o código pelo chip de OTP; true só com entrega confirmada pelo provedor. */
  sendCode(input: {
    deviceId: string;
    instanceName: string;
    apiUrl: string | null;
    phone: string;
    code: string;
    signupId: string;
    generation: number;
    /** Texto da mensagem: cadastro (padrão) ou recuperação de senha. */
    purpose?: "SIGNUP" | "RECOVERY";
  }): Promise<boolean>;
  /**
   * Limite por número antes de cada envio (o reenvio só traz o id do cadastro; o número vem do
   * banco). false segura o código: ele não sai.
   */
  allowSendTo?(phone: string): Promise<boolean>;
  /** Código de 6 dígitos; troca nos testes. */
  generateCode?(): string;
  hourlyLimit?: number;
  log?(event: string, context?: Record<string, unknown>): void;
};

const EMAIL_PATTERN = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;
const UUID_PATTERN = /^[0-9a-f]{8}-([0-9a-f]{4}-){3}[0-9a-f]{12}$/;

function cleanText(value: unknown, min: number, max: number): string | null | "INVALID" {
  if (value === undefined || value === null || value === "") return null;
  if (typeof value !== "string") return "INVALID";
  const text = value.trim().replace(/\s+/g, " ");
  if (text.length === 0) return null;
  return text.length >= min && text.length <= max ? text : "INVALID";
}

export function normalizeSignupEmail(value: unknown): string | null {
  if (typeof value !== "string") return null;
  const email = value.trim().toLowerCase();
  return email.length <= 320 && EMAIL_PATTERN.test(email) ? email : null;
}

export function normalizeSignupCnpj(value: unknown): string | null {
  const cnpj = normalizeCnpj(value);
  return validCnpj(cnpj) ? cnpj : null;
}

/** Número com DDD; 55 na frente quando vier só DDD + número. null quando não é celular válido. */
export function normalizeSignupPhone(value: unknown): string | null {
  if (typeof value !== "string") return null;
  const digits = value.replace(/\D/g, "");
  const full = digits.length === 10 || digits.length === 11 ? `55${digits}` : digits;
  return /^\d{12,13}$/.test(full) ? full : null;
}

/** E-mail de login de quem se cadastrou pelo site: o número validado (nunca recebe e-mail). */
export function signupLoginEmail(phone: string): string | null {
  return /^\d{10,13}$/.test(phone) ? `wa${phone}@${SIGNUP_LOGIN_EMAIL_DOMAIN}` : null;
}

/** Senha de 8 a 72 bytes (limite do bcrypt), com letra e número. */
export function validSignupPassword(value: unknown): value is string {
  return (
    typeof value === "string" &&
    value.length >= 8 &&
    new TextEncoder().encode(value).length <= 72 &&
    /\p{L}/u.test(value) &&
    /\d/.test(value)
  );
}

export function generateSetupToken(): string {
  const bytes = new Uint8Array(32);
  crypto.getRandomValues(bytes);
  return Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("");
}

/** Código de 6 dígitos sem viés (rejection sampling, como o OTP do paciente). */
export function generateSignupCode(): string {
  const values = new Uint32Array(1);
  const limit = Math.floor(0x1_0000_0000 / 1_000_000) * 1_000_000;
  for (;;) {
    crypto.getRandomValues(values);
    if (values[0]! < limit) return String(values[0]! % 1_000_000).padStart(6, "0");
  }
}

export type SiteSignup = Omit<SelfSignupInput, "consent" | "empresaId" | "conversationId"> & {
  captchaToken: string | null;
};

/** Corpo do site; null quando inválido. WhatsApp e aviso de privacidade são obrigatórios. */
export function parseSiteSignup(raw: unknown): SiteSignup | null {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return null;
  const body = raw as Record<string, unknown>;
  if (body.privacyAccepted !== true) return null;
  // Senha nunca vem no cadastro: ela só é aceita depois do código certo (set_password).
  if ("password" in body) return null;
  const storeName = cleanText(body.storeName, 2, 120);
  const ownerName = cleanText(body.ownerName, 2, 120);
  const legalName = cleanText(body.legalName, 2, 200);
  if (!storeName || storeName === "INVALID" || ownerName === "INVALID" || legalName === "INVALID")
    return null;
  const cnpj = normalizeSignupCnpj(body.cnpj);
  const email = normalizeSignupEmail(body.email);
  const phone = normalizeSignupPhone(body.phone);
  if (!cnpj || !email || !phone) return null;
  const captchaToken =
    typeof body.captchaToken === "string" &&
    body.captchaToken.length > 0 &&
    body.captchaToken.length <= 4096
      ? body.captchaToken
      : null;
  return { channel: "SITE", storeName, cnpj, email, ownerName, legalName, phone, captchaToken };
}

export type WhatsAppSignupMarker = {
  /** O marcador apareceu (mesmo com dado ruim). */
  requested: boolean;
  data: { storeName: string; cnpj: string; email: string } | null;
  responseWithoutMarker: string;
};

/**
 * Marcador do agente: `OPEN_MOBIPEDIDOS_SIGNUP|nome=...|cnpj=...|email=...` em linha isolada.
 * Sempre sai do texto (nunca chega ao cliente), com ou sem flag.
 */
export function parseWhatsAppSignupMarker(response: string): WhatsAppSignupMarker {
  let requested = false;
  let data: WhatsAppSignupMarker["data"] = null;
  const remaining = response.split(/\r?\n/).filter((line) => {
    const trimmed = line.trim();
    if (!trimmed.startsWith(MOBIPEDIDOS_SIGNUP_MARKER)) return true;
    if (!requested) {
      requested = true;
      const fields = new Map<string, string>();
      for (const part of trimmed.slice(MOBIPEDIDOS_SIGNUP_MARKER.length).split("|")) {
        const index = part.indexOf("=");
        if (index > 0) fields.set(part.slice(0, index).trim().toLowerCase(), part.slice(index + 1));
      }
      const storeName = cleanText(fields.get("nome"), 2, 120);
      const cnpj = normalizeSignupCnpj(fields.get("cnpj"));
      const email = normalizeSignupEmail(fields.get("email"));
      data =
        storeName && storeName !== "INVALID" && cnpj && email ? { storeName, cnpj, email } : null;
    }
    return false;
  });
  return {
    requested,
    data,
    responseWithoutMarker: remaining
      .join("\n")
      .replace(/\n{3,}/g, "\n\n")
      .trim(),
  };
}

export const WHATSAPP_SIGNUP_PROMPT = `\n\nCADASTRO DE LOJA NO MOBIPEDIDOS (cardápio digital, plano grátis): se um lojista quiser cadastrar a loja, peça só o nome da loja, o CNPJ e o e-mail de acesso. NUNCA peça senha, cartão ou dado bancário pelo WhatsApp. Com os três dados, emita em uma linha isolada, no máximo uma vez: ${MOBIPEDIDOS_SIGNUP_MARKER}|nome=<nome da loja>|cnpj=<CNPJ>|email=<e-mail>. O sistema manda para o e-mail o link de confirmar e criar a senha; não escreva link nem diga que a loja já foi criada.`;

function rpcObject(data: unknown): Record<string, unknown> | null {
  return data && typeof data === "object" && !Array.isArray(data)
    ? (data as Record<string, unknown>)
    : null;
}

/** Limites de uma tentativa: a origem (IP ou conversa), o número, o CNPJ e o e-mail, em hash. */
export function signupRateKeys(input: {
  origin: { scope: "ip" | "wa"; value: string };
  phone: string;
  cnpj: string;
  email: string;
}): RateLimitKey[] {
  const keys: RateLimitKey[] = [
    { scope: input.origin.scope, value: input.origin.value, limit: 5, windowSeconds: 3600 },
  ];
  if (input.origin.scope !== "wa")
    keys.push({ scope: "phone", value: input.phone, limit: 3, windowSeconds: 3600 });
  keys.push(
    { scope: "cnpj", value: input.cnpj, limit: 3, windowSeconds: 3600 },
    { scope: "email", value: input.email, limit: 3, windowSeconds: 3600 },
  );
  return keys;
}

/** true quando todos os limites aceitam; erro do banco derruba a tentativa (fail closed). */
export async function consumeSignupLimits(
  deps: Pick<SelfSignupDependencies, "rpc" | "sha256Hex">,
  keys: RateLimitKey[],
): Promise<boolean> {
  for (const key of keys) {
    const { data, error } = await deps.rpc("consume_public_simulator_rate_limit", {
      p_rate_key: `mobipedidos-signup:${key.scope}:${await deps.sha256Hex(key.value)}`,
      p_limit: key.limit,
      p_window_seconds: key.windowSeconds,
    });
    if (error) throw new Error("mobipedidos_signup_rate_limit_failed");
    if (data !== true) return false;
  }
  return true;
}

function signupPayload(input: SelfSignupInput, hourlyLimit: number): Record<string, unknown> {
  const payload: Record<string, unknown> = {
    channel: input.channel,
    cnpj: input.cnpj,
    storeName: input.storeName,
    email: input.email,
    phone: input.phone,
    consent: input.consent,
    hourlyLimit: String(hourlyLimit),
  };
  if (input.ownerName) payload.ownerName = input.ownerName;
  if (input.legalName) payload.legalName = input.legalName;
  if (input.empresaId) payload.empresaId = input.empresaId;
  if (input.conversationId) payload.conversationId = input.conversationId;
  return payload;
}

async function failSignup(deps: SelfSignupDependencies, signupId: string, code: string) {
  await Promise.resolve(
    deps.rpc("eva_mobipedidos_signup_fail", { p_signup_id: signupId, p_code: code }),
  ).catch(() => undefined);
}

/** Convite por e-mail (a senha nasce no link). Conta morta de cadastro anterior sai uma vez. */
async function inviteOwner(
  deps: SelfSignupDependencies,
  signup: { signupId: string; email: string; name: string; channel: SignupChannel },
): Promise<"EMAIL_SENT" | "EMAIL_IN_USE" | "FAILED"> {
  const log = deps.log ?? (() => undefined);
  const invite = () =>
    deps.inviteUser({ email: signup.email, name: signup.name, signupId: signup.signupId });
  let created: { userId: string | null; emailInUse: boolean };
  try {
    created = await invite();
    if (!created.userId && created.emailInUse) {
      // Conta morta de um cadastro anterior (nunca confirmada, nunca usada): sai e tenta de novo.
      // Conta de verdade nunca aparece aqui (a função no banco filtra).
      const stale = await deps.rpc("eva_mobipedidos_signup_stale_user", { p_email: signup.email });
      if (!stale.error && typeof stale.data === "string" && UUID_PATTERN.test(stale.data)) {
        await deps.deleteUser(stale.data);
        created = await invite();
      }
    }
  } catch {
    await failSignup(deps, signup.signupId, "user_unavailable");
    log("mobipedidos_signup_failed", { channel: signup.channel, code: "user_unavailable" });
    return "FAILED";
  }
  if (!created.userId) {
    const code = created.emailInUse ? "email_in_use" : "user_unavailable";
    await failSignup(deps, signup.signupId, code);
    log("mobipedidos_signup_failed", { channel: signup.channel, code });
    return created.emailInUse ? "EMAIL_IN_USE" : "FAILED";
  }
  log("mobipedidos_signup_email_sent", { channel: signup.channel });
  return "EMAIL_SENT";
}

/** Gera o código, grava só o HMAC e manda pelo chip de OTP. */
export async function issueSignupCode(
  deps: SelfSignupDependencies,
  signupId: string,
): Promise<SelfSignupOutcome> {
  const code = (deps.generateCode ?? generateSignupCode)();
  const digest = await deps.codeDigest(signupId, code);
  if (!digest) return { status: "FAILED" };
  const issued = await deps.rpc("eva_mobipedidos_signup_otp_issue", {
    p_signup_id: signupId,
    p_code_hash: digest,
    p_device_id: deps.otpDeviceId ?? null,
    p_hourly_limit: deps.codesHourlyLimit ?? 60,
  });
  const result = rpcObject(issued.data);
  if (issued.error || !result) throw new Error("mobipedidos_signup_unavailable");
  if (result.status === "RATE_LIMITED" || result.status === "DISABLED")
    return { status: result.status };
  if (result.status === "NO_ROUTE") return { status: "NO_ROUTE" };
  if (result.status !== "READY") return { status: "FAILED" };
  if (deps.allowSendTo && !(await deps.allowSendTo(String(result.phone))))
    return { status: "RATE_LIMITED" };
  const sent = await deps
    .sendCode({
      deviceId: String(result.deviceId),
      instanceName: String(result.instanceName ?? ""),
      apiUrl: typeof result.apiUrl === "string" ? result.apiUrl : null,
      phone: String(result.phone),
      code,
      signupId,
      generation: Number(result.generation),
    })
    .catch(() => false);
  (deps.log ?? (() => undefined))(
    sent ? "mobipedidos_signup_code_sent" : "mobipedidos_signup_code_failed",
    {},
  );
  return sent ? { status: "CODE_SENT", signupId } : { status: "FAILED" };
}

/**
 * Site: reserva o CNPJ e manda o código para o WhatsApp. A conta e a loja só nascem depois do
 * número validado (verifySignupCode) e da senha criada (setSignupPassword).
 */
export async function startSiteSignup(
  deps: SelfSignupDependencies,
  input: SelfSignupInput,
): Promise<SelfSignupOutcome> {
  const reserved = await deps.rpc("eva_mobipedidos_signup_reserve", {
    p_input: signupPayload(input, deps.hourlyLimit ?? 200),
  });
  const reserve = rpcObject(reserved.data);
  if (reserved.error || !reserve) throw new Error("mobipedidos_signup_unavailable");
  const status = reserve.status;
  if (status === "DISABLED" || status === "DUPLICATE" || status === "RATE_LIMITED")
    return { status };
  if (status !== "RESERVED" && status !== "PENDING") return { status: "FAILED" };
  // A mesma pessoa voltando antes de criar a senha: outro código (o banco zera a validação).
  return issueSignupCode(deps, String(reserve.signupId ?? ""));
}

/**
 * Confere o código do WhatsApp. Código certo: devolve o token de uso único para criar a senha (o
 * banco guarda só o hash, por 15 minutos). Nenhuma conta nasce aqui.
 */
export async function verifySignupCode(
  deps: SelfSignupDependencies,
  signupId: string,
  code: string,
): Promise<VerifyOutcome> {
  return checkCode(deps, {
    id: signupId,
    code,
    digestKey: signupId,
    rpc: "eva_mobipedidos_signup_otp_verify",
    idArg: "p_signup_id",
    event: "mobipedidos_signup_phone_verified",
  });
}

async function checkCode(
  deps: SelfSignupDependencies,
  target: {
    id: string;
    code: string;
    digestKey: string;
    rpc: string;
    idArg: string;
    event: string;
  },
): Promise<VerifyOutcome> {
  if (!UUID_PATTERN.test(target.id) || !SIGNUP_CODE_PATTERN.test(target.code))
    return { status: "INVALID", remaining: 0 };
  const digest = await deps.codeDigest(target.digestKey, target.code);
  if (!digest) return { status: "FAILED" };
  const setupToken = (deps.generateSetupToken ?? generateSetupToken)();
  if (!SIGNUP_SETUP_TOKEN_PATTERN.test(setupToken)) return { status: "FAILED" };
  const checked = await deps.rpc(target.rpc, {
    [target.idArg]: target.id,
    p_code_hash: digest,
    p_setup_hash: await setupHash(deps, setupToken),
  });
  const result = rpcObject(checked.data);
  if (checked.error || !result) throw new Error("mobipedidos_signup_unavailable");
  if (result.status === "INVALID")
    return { status: "INVALID", remaining: Number(result.remaining ?? 0) };
  if (result.status === "EXPIRED" || result.status === "LOCKED") return { status: result.status };
  if (result.status !== "VERIFIED") return { status: "FAILED" };
  (deps.log ?? (() => undefined))(target.event, {});
  return { status: "VERIFIED", setupToken };
}

function setupHash(deps: Pick<SelfSignupDependencies, "sha256Hex">, token: string) {
  return deps.sha256Hex(`mobipedidos-signup-setup:${token}`);
}

/**
 * Site: com o token do código certo, cria a conta de login (o número) com a senha escolhida e a
 * loja nasce na hora. O token vale uma vez: quem chama primeiro leva. Falha depois disso apaga a
 * conta criada e derruba o cadastro (o CNPJ fica livre para recomeçar).
 */
export async function setSignupPassword(
  deps: SelfSignupDependencies,
  signupId: string,
  setupToken: string,
  password: string,
): Promise<PasswordOutcome> {
  const log = deps.log ?? (() => undefined);
  if (!validSignupPassword(password)) return { status: "WEAK_PASSWORD" };
  if (!UUID_PATTERN.test(signupId) || !SIGNUP_SETUP_TOKEN_PATTERN.test(setupToken))
    return { status: "INVALID" };
  const createLoginUser = deps.createLoginUser;
  if (!createLoginUser) return { status: "FAILED" };
  const claimed = await deps.rpc("eva_mobipedidos_signup_password_claim", {
    p_signup_id: signupId,
    p_setup_hash: await setupHash(deps, setupToken),
  });
  const claim = rpcObject(claimed.data);
  if (claimed.error || !claim) throw new Error("mobipedidos_signup_unavailable");
  if (claim.status !== "READY") return { status: "INVALID" };
  const loginEmail = String(claim.loginEmail ?? "");
  if (!loginEmail.endsWith(`@${SIGNUP_LOGIN_EMAIL_DOMAIN}`)) {
    await failSignup(deps, signupId, "login_unavailable");
    return { status: "FAILED" };
  }
  const create = () =>
    createLoginUser({ loginEmail, password, name: String(claim.name ?? ""), signupId });
  let created: { userId: string | null; exists: boolean };
  try {
    created = await create();
    if (!created.userId && created.exists) {
      // Conta de login de um cadastro anterior que morreu antes da loja: sai e tenta de novo.
      // Conta com loja ou já usada nunca aparece aqui (a função no banco filtra).
      const stale = await deps.rpc("eva_mobipedidos_signup_stale_login", {
        p_login_email: loginEmail,
      });
      if (!stale.error && typeof stale.data === "string" && UUID_PATTERN.test(stale.data)) {
        await deps.deleteUser(stale.data);
        created = await create();
      }
    }
  } catch {
    await failSignup(deps, signupId, "user_unavailable");
    log("mobipedidos_signup_failed", { channel: "SITE", code: "user_unavailable" });
    return { status: "FAILED" };
  }
  if (!created.userId) {
    const code = created.exists ? "phone_in_use" : "user_unavailable";
    await failSignup(deps, signupId, code);
    log("mobipedidos_signup_failed", { channel: "SITE", code });
    return { status: created.exists ? "PHONE_IN_USE" : "FAILED" };
  }
  const userId = created.userId;
  const result = await Promise.resolve(
    deps.rpc("eva_mobipedidos_signup_provision_phone", {
      p_signup_id: signupId,
      p_user_id: userId,
    }),
  ).catch(() => ({ data: null, error: { code: "exception" } }));
  const receipt = rpcObject(result.data);
  if (result.error || receipt?.status !== "PROVISIONED") {
    await Promise.resolve(deps.deleteUser(userId)).catch(() => undefined);
    await failSignup(deps, signupId, "provision_failed");
    log("mobipedidos_signup_failed", { channel: "SITE", code: "provision_failed" });
    return { status: "FAILED" };
  }
  log("mobipedidos_signup_provisioned", { channel: "SITE" });
  return {
    status: "PROVISIONED",
    storeSlug: typeof receipt.storeSlug === "string" ? receipt.storeSlug : null,
    loginEmail,
  };
}

/** WhatsApp: a conversa prova o número; reserva e manda o convite por e-mail. */
export async function runWhatsAppSignup(
  deps: SelfSignupDependencies,
  input: SelfSignupInput,
): Promise<SelfSignupOutcome> {
  const reserved = await deps.rpc("eva_mobipedidos_signup_reserve", {
    p_input: signupPayload(input, deps.hourlyLimit ?? 200),
  });
  const reserve = rpcObject(reserved.data);
  if (reserved.error || !reserve) throw new Error("mobipedidos_signup_unavailable");
  const status = reserve.status;
  if (status === "DISABLED" || status === "DUPLICATE" || status === "RATE_LIMITED")
    return { status };
  if (status === "PENDING") {
    const sent = await deps.resendInvite(input.email).catch(() => false);
    return { status: sent ? "EMAIL_SENT" : "FAILED" };
  }
  if (status !== "RESERVED") return { status: "FAILED" };
  const sent = await inviteOwner(deps, {
    signupId: String(reserve.signupId ?? ""),
    email: input.email,
    name: input.ownerName ?? input.storeName,
    channel: "WHATSAPP",
  });
  return { status: sent };
}

/**
 * Esqueci a senha (conta do número): pede ou repede o código para o número. Número sem conta
 * recebe a mesma resposta (CODE_SENT) e nada sai. O id do pedido vem de quem chama.
 */
export async function issueRecoveryCode(
  deps: SelfSignupDependencies,
  recoveryId: string,
  phone: string,
): Promise<RecoveryOutcome> {
  if (!UUID_PATTERN.test(recoveryId) || !/^\d{10,13}$/.test(phone)) return { status: "INVALID" };
  const code = (deps.generateCode ?? generateSignupCode)();
  const digest = await deps.codeDigest(`recovery:${recoveryId}`, code);
  if (!digest) return { status: "FAILED" };
  const issued = await deps.rpc("eva_mobipedidos_signup_recovery_issue", {
    p_recovery_id: recoveryId,
    p_phone: phone,
    p_code_hash: digest,
    p_device_id: deps.otpDeviceId ?? null,
    p_hourly_limit: deps.codesHourlyLimit ?? 60,
  });
  const result = rpcObject(issued.data);
  if (issued.error || !result) throw new Error("mobipedidos_signup_unavailable");
  const log = deps.log ?? (() => undefined);
  if (result.status === "SILENT") return { status: "CODE_SENT", recoveryId };
  if (
    result.status === "RATE_LIMITED" ||
    result.status === "DISABLED" ||
    result.status === "NO_ROUTE" ||
    result.status === "INVALID"
  )
    return { status: result.status };
  if (result.status !== "READY") return { status: "FAILED" };
  const sent = await deps
    .sendCode({
      deviceId: String(result.deviceId),
      instanceName: String(result.instanceName ?? ""),
      apiUrl: typeof result.apiUrl === "string" ? result.apiUrl : null,
      phone: String(result.phone),
      code,
      signupId: `recovery:${recoveryId}`,
      generation: Number(result.generation),
      purpose: "RECOVERY",
    })
    .catch(() => false);
  // A resposta é a mesma com ou sem entrega: não revela se o número tem conta.
  log(sent ? "mobipedidos_recovery_code_sent" : "mobipedidos_recovery_code_failed", {});
  return { status: "CODE_SENT", recoveryId };
}

/** Confere o código da recuperação; certo, devolve o token de uso único para a senha nova. */
export function verifyRecoveryCode(
  deps: SelfSignupDependencies,
  recoveryId: string,
  code: string,
): Promise<VerifyOutcome> {
  return checkCode(deps, {
    id: recoveryId,
    code,
    digestKey: `recovery:${recoveryId}`,
    rpc: "eva_mobipedidos_signup_recovery_verify",
    idArg: "p_recovery_id",
    event: "mobipedidos_recovery_verified",
  });
}

/** Troca o token pela senha nova da conta do número, uma vez só. */
export async function setRecoveryPassword(
  deps: SelfSignupDependencies,
  recoveryId: string,
  setupToken: string,
  password: string,
): Promise<RecoveryPasswordOutcome> {
  if (!validSignupPassword(password)) return { status: "WEAK_PASSWORD" };
  if (!UUID_PATTERN.test(recoveryId) || !SIGNUP_SETUP_TOKEN_PATTERN.test(setupToken))
    return { status: "INVALID" };
  const update = deps.updateLoginPassword;
  if (!update) return { status: "FAILED" };
  const claimed = await deps.rpc("eva_mobipedidos_signup_recovery_claim", {
    p_recovery_id: recoveryId,
    p_setup_hash: await setupHash(deps, setupToken),
  });
  const claim = rpcObject(claimed.data);
  if (claimed.error || !claim) throw new Error("mobipedidos_signup_unavailable");
  if (claim.status !== "READY") return { status: "INVALID" };
  const userId = String(claim.userId ?? "");
  const loginEmail = String(claim.loginEmail ?? "");
  if (!UUID_PATTERN.test(userId) || !loginEmail.endsWith(`@${SIGNUP_LOGIN_EMAIL_DOMAIN}`))
    return { status: "FAILED" };
  const changed = await update(userId, password).catch(() => false);
  (deps.log ?? (() => undefined))(
    changed ? "mobipedidos_recovery_done" : "mobipedidos_recovery_failed",
    {},
  );
  return changed ? { status: "DONE", loginEmail } : { status: "FAILED" };
}

export type SignupUser = {
  id: string;
  email?: string | null;
  email_confirmed_at?: string | null;
  app_metadata?: Record<string, unknown> | null;
};

/** A loja nasce aqui: usuário do próprio JWT, com o e-mail confirmado e a marca do cadastro. */
export async function completeSelfSignup(
  deps: Pick<SelfSignupDependencies, "rpc" | "log">,
  user: SignupUser,
): Promise<CompleteOutcome> {
  const signupId = user.app_metadata?.eva_mobipedidos_signup;
  if (typeof signupId !== "string" || !UUID_PATTERN.test(signupId)) return { status: "NOT_SIGNUP" };
  if (!user.email_confirmed_at) return { status: "NOT_CONFIRMED" };
  const result = await Promise.resolve(
    deps.rpc("eva_mobipedidos_signup_provision", { p_signup_id: signupId, p_user_id: user.id }),
  ).catch(() => ({ data: null, error: { code: "exception" } }));
  const receipt = rpcObject(result.data);
  if (result.error || receipt?.status !== "PROVISIONED") {
    deps.log?.("mobipedidos_signup_failed", { code: "provision_failed" });
    return { status: "FAILED" };
  }
  deps.log?.("mobipedidos_signup_provisioned", {});
  return {
    status: "PROVISIONED",
    storeSlug: typeof receipt.storeSlug === "string" ? receipt.storeSlug : null,
  };
}

/** Texto do código no WhatsApp. O código vai só ao número que pediu o cadastro. */
export function signupCodeMessage(code: string): string {
  return `Seu código para cadastrar a loja no MobiPedidos é ${code}. Ele expira em 10 minutos. Não compartilhe este código.`;
}

/** Texto do código de recuperação de senha. */
export function recoveryCodeMessage(code: string): string {
  return `Seu código para trocar a senha do MobiPedidos é ${code}. Ele expira em 10 minutos. Não compartilhe este código. Se não foi você, ignore esta mensagem.`;
}

/** Resposta fixa do WhatsApp. Nunca leva link e nunca diz se o e-mail ou o CNPJ têm dono. */
export function whatsappSignupReply(outcome: SelfSignupOutcome | "INVALID"): string {
  if (outcome === "INVALID")
    return "Não consegui conferir os dados. Me mande de novo o nome da loja, o CNPJ (só números) e o e-mail de acesso.";
  switch (outcome.status) {
    case "EMAIL_SENT":
      return "Pronto! Enviamos para o e-mail informado o link para confirmar o cadastro e criar sua senha. Abra o link pelo e-mail; sua loja no plano grátis fica pronta assim que você entrar. Não envie senha pelo WhatsApp.";
    case "RATE_LIMITED":
      return "Recebemos muitos pedidos de cadastro agora. Tente de novo em alguns minutos.";
    case "DISABLED":
      return `O cadastro pelo WhatsApp ainda não está disponível. Você pode cadastrar sua loja em ${MOBIPEDIDOS_WEB_ORIGIN}/auth.`;
    default:
      return `Não foi possível concluir o cadastro por aqui. Se você já tem conta, entre em ${MOBIPEDIDOS_WEB_ORIGIN}/auth ou recupere a senha. Se o CNPJ já estiver cadastrado, fale com o nosso suporte.`;
  }
}

type AdminAuth = {
  createUser?(input: Record<string, unknown>): Promise<{
    data: { user: { id: string } | null } | null;
    error: unknown;
  }>;
  inviteUserByEmail(
    email: string,
    options: Record<string, unknown>,
  ): Promise<{ data: { user: { id: string } | null } | null; error: unknown }>;
  updateUserById(id: string, input: Record<string, unknown>): Promise<{ error: unknown }>;
  deleteUser(id: string): Promise<{ error: unknown }>;
};

function isEmailInUse(error: unknown): boolean {
  const value = error as { code?: unknown; status?: unknown; message?: unknown } | null;
  return (
    value?.code === "email_exists" ||
    value?.code === "user_already_exists" ||
    (value?.status === 422 &&
      typeof value?.message === "string" &&
      /already (been )?registered/i.test(value.message))
  );
}

/**
 * Chat: convite por e-mail, como o convite de staff da EVA (a senha nasce no link). Site: a conta
 * de login do número, com a senha do fluxo. A marca do cadastro fica em app_metadata, que só o
 * servidor escreve. O e-mail de contato nunca vai para a conta do site.
 */
export function createSelfSignupAuth(
  admin: AdminAuth,
): Pick<
  SelfSignupDependencies,
  "inviteUser" | "resendInvite" | "deleteUser" | "createLoginUser" | "updateLoginPassword"
> {
  return {
    updateLoginPassword: async (userId, password) => {
      const { error } = await admin.updateUserById(userId, { password });
      return !error;
    },
    createLoginUser: async ({ loginEmail, password, name, signupId }) => {
      if (!admin.createUser) throw new Error("mobipedidos_signup_user_unavailable");
      const { data, error } = await admin.createUser({
        email: loginEmail,
        password,
        // O número foi provado pelo código: o e-mail de login nasce confirmado e ninguém o recebe.
        email_confirm: true,
        user_metadata: { full_name: name },
        app_metadata: { eva_mobipedidos_signup: signupId },
      });
      if (isEmailInUse(error)) return { userId: null, exists: true };
      if (error || !data?.user?.id) throw new Error("mobipedidos_signup_user_unavailable");
      return { userId: data.user.id, exists: false };
    },
    inviteUser: async ({ email, name, signupId }) => {
      const { data, error } = await admin.inviteUserByEmail(email, {
        redirectTo: SIGNUP_INVITE_REDIRECT,
        data: { full_name: name },
      });
      if (isEmailInUse(error)) return { userId: null, emailInUse: true };
      if (error || !data?.user?.id) throw new Error("mobipedidos_signup_user_unavailable");
      const marked = await admin.updateUserById(data.user.id, {
        app_metadata: { eva_mobipedidos_signup: signupId },
      });
      if (marked.error) {
        await admin.deleteUser(data.user.id);
        throw new Error("mobipedidos_signup_user_unavailable");
      }
      return { userId: data.user.id, emailInUse: false };
    },
    // O Auth recusa convite para conta já confirmada; para a não confirmada, manda de novo.
    resendInvite: async (email) => {
      const { error } = await admin.inviteUserByEmail(email, {
        redirectTo: SIGNUP_INVITE_REDIRECT,
      });
      return !error;
    },
    deleteUser: async (userId) => {
      await admin.deleteUser(userId);
    },
  };
}
