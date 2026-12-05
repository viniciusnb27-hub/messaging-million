import { sha256Hex } from "../_shared/hash.ts";
import {
  completeSelfSignup,
  consumeSignupLimits,
  createSelfSignupAuth,
  issueRecoveryCode,
  issueSignupCode,
  normalizeSignupPhone,
  recoveryCodeMessage,
  parseSiteSignup,
  setRecoveryPassword,
  setSignupPassword,
  SIGNUP_CODE_PATTERN,
  SIGNUP_SETUP_TOKEN_PATTERN,
  signupCodeMessage,
  signupRateKeys,
  startSiteSignup,
  verifyRecoveryCode,
  verifySignupCode,
  type SelfSignupDependencies,
} from "../_shared/mobipedidos-self-signup.ts";
import { patientOtpDigest } from "../_shared/patient-otp-digest.ts";
import { sendText } from "../_shared/whatsappProvider.ts";
import {
  captchaProvider,
  clientIp,
  defaultVerifyCaptcha,
} from "../gestor-public-onboarding/handler.ts";
import {
  createServiceClient,
  createUserClient,
  errorResponse,
  getDeviceCredentials,
  handlePreflight,
  HttpError,
  jsonResponse,
  logEvent,
  readLimitedText,
  requirePost,
} from "../_shared/request-security.ts";

// Autocadastro do lojista MobiPedidos pelo site do cardápio (botão "Cadastre sua loja").
// Travas: flags eva.mobipedidos_self_signup e eva.mobipedidos_self_signup_phone_code (DESLIGADAS);
// desligadas, a reserva devolve DISABLED e nada é criado nem enviado.
//
// O código de uso único pelo WhatsApp da EVA é a prova (pedido do dono, 20261116000000):
// - signup (sem JWT): reserva o CNPJ e manda o código de 6 dígitos para o WhatsApp informado.
// - resend_code (sem JWT): código novo (no máximo 3 envios, 60 s entre eles).
// - verify_code (sem JWT): confere o código (5 tentativas); certo, devolve o token de uso único
//   (15 minutos) que libera o campo de senha.
// - set_password (sem JWT): token + senha; a conta de login nasce (o número, e-mail sintético já
//   confirmado) e a loja nasce na hora. O site entra com WhatsApp + senha.
// - complete (JWT do próprio usuário): só o cadastro pelo chat (convite por e-mail).
// - recover_start / recover_resend / recover_verify / recover_set_password (sem JWT): esqueci a
//   senha da conta do número, por código no WhatsApp. Número sem conta recebe a mesma resposta e
//   nenhuma mensagem.
// O e-mail digitado é contato não confirmado: não é login e não vai para a conta.
// O código sai pelo chip MOBIPEDIDOS_SIGNUP_OTP_DEVICE (id do chip) ou, sem ele, pelo chip de OTP
// da EVA (a rota do cadastro do paciente). Só o HMAC fica no banco.
// Anti-abuso: limites por IP, número, CNPJ e e-mail (consume_public_simulator_rate_limit), teto
// global por hora no banco, teto global de códigos por hora no chip
// (MOBIPEDIDOS_SIGNUP_CODES_HOURLY_LIMIT, padrão 60) e o próprio código. CAPTCHA opcional: só vale se
// MOBIPEDIDOS_SIGNUP_CAPTCHA_PROVIDER e _SECRET estiverem configurados (provedor inválido ou sem
// segredo fecha o cadastro). Toda recusa é genérica.
// Cada envio de código passa pelo limite do número (6 por dia, chave phone), no envio e no reenvio.

const GENERIC = "Não foi possível concluir o cadastro. Confira os dados ou tente mais tarde.";
const RATE_LIMITED = "Muitas tentativas. Aguarde e tente de novo.";
const MAX_BODY_BYTES = 16_000;
const UUID_PATTERN = /^[0-9a-f]{8}-([0-9a-f]{4}-){3}[0-9a-f]{12}$/;

function positiveInteger(value: string | undefined, fallback: number): number {
  const parsed = Number(value);
  return Number.isInteger(parsed) && parsed > 0 ? parsed : fallback;
}

function parseBody(text: string): Record<string, unknown> | null {
  try {
    const value = JSON.parse(text);
    return value && typeof value === "object" && !Array.isArray(value)
      ? (value as Record<string, unknown>)
      : null;
  } catch {
    return null;
  }
}

type Service = ReturnType<typeof createServiceClient>;

/** Envio do código: trilha em message_delivery_outbox e o provedor do chip de OTP. */
function codeSender(service: Service): SelfSignupDependencies["sendCode"] {
  return async ({ deviceId, instanceName, apiUrl, phone, code, signupId, generation, purpose }) => {
    const credentials = await getDeviceCredentials(service, deviceId);
    if (!credentials.instance_token || !instanceName.trim()) return false;
    const { data: outbox, error: outboxError } = await service
      .from("message_delivery_outbox")
      .insert({
        conversation_id: null,
        device_id: deviceId,
        source: "mobipedidos_signup_otp",
        idempotency_key: `mobipedidos-signup:${signupId}:${generation}`,
        // O código nunca fica gravado: só a descrição.
        content:
          purpose === "RECOVERY"
            ? "Código de troca de senha MobiPedidos"
            : "Código de cadastro da loja MobiPedidos",
        status: "sending",
        attempt_count: 1,
        last_attempt_at: new Date().toISOString(),
      })
      .select("id")
      .single();
    if (outboxError || !outbox?.id) return false;
    const finish = (status: string, messageId: string | null = null) =>
      service
        .from("message_delivery_outbox")
        .update({
          status,
          provider_message_id: messageId,
          ...(status === "sent" ? { sent_at: new Date().toISOString() } : {}),
          updated_at: new Date().toISOString(),
        })
        .eq("id", outbox.id)
        .eq("status", "sending");
    try {
      const sent = await sendText(
        {
          provider: "uazapi",
          api_url: credentials.api_url ?? apiUrl ?? "",
          instance_name: instanceName,
          api_token: credentials.api_token,
          instance_token: credentials.instance_token,
          admin_token: credentials.admin_token,
        },
        phone,
        purpose === "RECOVERY" ? recoveryCodeMessage(code) : signupCodeMessage(code),
      );
      if (!sent.messageId || sent.outcome !== "confirmed") {
        await finish("delivery_unknown");
        return false;
      }
      await finish("sent", sent.messageId);
      return true;
    } catch {
      await finish("delivery_unknown");
      return false;
    }
  };
}

const PHONE_DAILY_CODES = 6;

/** Chip separado para o código; configurado errado fecha o envio (nunca cai em outro chip). */
function otpDeviceId(): string | null {
  const raw = Deno.env.get("MOBIPEDIDOS_SIGNUP_OTP_DEVICE")?.trim().toLowerCase() ?? "";
  if (!raw) return null;
  if (!UUID_PATTERN.test(raw)) throw new HttpError(503, "signup_unavailable", GENERIC);
  return raw;
}

function signupDeps(service: Service): SelfSignupDependencies {
  return {
    otpDeviceId: otpDeviceId(),
    allowSendTo: (phone) =>
      consumeSignupLimits({ rpc: (fn, args) => service.rpc(fn, args), sha256Hex }, [
        { scope: "phone-code", value: phone, limit: PHONE_DAILY_CODES, windowSeconds: 86_400 },
      ]),
    rpc: (fn, args) => service.rpc(fn, args),
    sha256Hex,
    ...createSelfSignupAuth(service.auth.admin as never),
    // O mesmo HMAC do OTP do paciente, com o cadastro na chave (outro uso, outro hash).
    codeDigest: (signupId, code) => patientOtpDigest(`mobipedidos-signup:${signupId}`, code),
    sendCode: codeSender(service),
    hourlyLimit: positiveInteger(Deno.env.get("MOBIPEDIDOS_SIGNUP_HOURLY_LIMIT"), 200),
    codesHourlyLimit: positiveInteger(Deno.env.get("MOBIPEDIDOS_SIGNUP_CODES_HOURLY_LIMIT"), 60),
    log: logEvent,
  };
}

function requireIp(request: Request) {
  // Sem IP confiável não há limite: recusa em vez de juntar todos num balde só.
  const ip = clientIp(request, 0);
  if (!ip) throw new HttpError(400, "signup_rejected", GENERIC);
  return ip;
}

async function limited(service: Service, keys: Parameters<typeof consumeSignupLimits>[1]) {
  const allowed = await consumeSignupLimits(
    { rpc: (fn, args) => service.rpc(fn, args), sha256Hex },
    keys,
  ).catch(() => {
    throw new HttpError(503, "rate_limit_failed", GENERIC);
  });
  if (!allowed) throw new HttpError(429, "rate_limited", RATE_LIMITED);
}

function signupId(body: Record<string, unknown>): string {
  const id = typeof body.signupId === "string" ? body.signupId.toLowerCase() : "";
  if (!UUID_PATTERN.test(id))
    throw new HttpError(422, "invalid_payload", "Confira os dados informados.");
  return id;
}

async function complete(request: Request): Promise<Response> {
  const authorization = request.headers.get("authorization");
  if (!authorization?.startsWith("Bearer "))
    throw new HttpError(401, "unauthorized", "Entre com o seu e-mail e senha.");
  const { data, error } = await createUserClient(request).auth.getUser();
  if (error || !data.user)
    throw new HttpError(401, "unauthorized", "Entre com o seu e-mail e senha.");
  const service = createServiceClient();
  await limited(service, [
    { scope: "complete", value: data.user.id, limit: 20, windowSeconds: 3600 },
  ]);
  const outcome = await completeSelfSignup(
    { rpc: (fn, args) => service.rpc(fn, args), log: logEvent },
    data.user,
  );
  if (outcome.status === "PROVISIONED")
    return jsonResponse(request, 200, { status: "PROVISIONED", storeSlug: outcome.storeSlug });
  if (outcome.status === "NOT_CONFIRMED")
    throw new HttpError(409, "email_not_confirmed", "Confirme seu e-mail para criar a loja.");
  if (outcome.status === "NOT_SIGNUP") return jsonResponse(request, 200, { status: "NOT_SIGNUP" });
  throw new HttpError(409, "signup_rejected", GENERIC);
}

/**
 * CAPTCHA opcional: a trava é o código pelo WhatsApp (só quem tem o número segue), os limites e o
 * teto de códigos por hora. Configurado pela metade (provedor inválido ou sem segredo) fecha.
 */
function captchaConfig() {
  const provider = captchaProvider(Deno.env.get("MOBIPEDIDOS_SIGNUP_CAPTCHA_PROVIDER"));
  const secret = Deno.env.get("MOBIPEDIDOS_SIGNUP_CAPTCHA_SECRET");
  if (provider === "INVALID" || (provider !== "OFF" && !secret))
    throw new HttpError(503, "signup_unavailable", GENERIC);
  return { provider, secret: secret ?? "" };
}

async function requireCaptcha(
  config: ReturnType<typeof captchaConfig>,
  token: unknown,
  remoteIp: string,
): Promise<void> {
  if (config.provider === "OFF") return;
  const value =
    typeof token === "string" && token.length > 0 && token.length <= 4096 ? token : null;
  const passed =
    value !== null &&
    (await defaultVerifyCaptcha({
      provider: config.provider,
      secret: config.secret,
      token: value,
      remoteIp,
    }).catch(() => false));
  if (!passed) throw new HttpError(400, "signup_rejected", GENERIC);
}

async function signup(request: Request, raw: Record<string, unknown> | null): Promise<Response> {
  const captchaSettings = captchaConfig();
  const captcha = captchaSettings.provider;
  const { action: _action, ...fields } = raw ?? {};
  const input = parseSiteSignup(fields);
  if (!input) throw new HttpError(422, "invalid_payload", "Confira os dados informados.");
  const ip = requireIp(request);
  const service = createServiceClient();
  await limited(
    service,
    signupRateKeys({
      origin: { scope: "ip", value: ip.key },
      phone: input.phone,
      cnpj: input.cnpj,
      email: input.email,
    }),
  );
  await requireCaptcha(captchaSettings, input.captchaToken, ip.raw);
  const userAgent = request.headers.get("user-agent");
  const outcome = await startSiteSignup(signupDeps(service), {
    ...input,
    empresaId: null,
    conversationId: null,
    consent: {
      type: "PRIVACY_NOTICE",
      status: "GRANTED",
      grantedAt: new Date().toISOString(),
      channel: "MOBIPEDIDOS_SITE",
      ipHash: await sha256Hex(`mobipedidos-signup:${ip.key}`),
      userAgentHash: userAgent ? await sha256Hex(userAgent.slice(0, 512)) : null,
      captcha,
    },
  });
  if (outcome.status === "CODE_SENT")
    return jsonResponse(request, 201, { status: "CODE_SENT", signupId: outcome.signupId });
  if (outcome.status === "RATE_LIMITED") throw new HttpError(429, "rate_limited", RATE_LIMITED);
  if (outcome.status === "DISABLED")
    throw new HttpError(404, "signup_disabled", "Cadastro de lojas indisponível no momento.");
  // DUPLICATE, EMAIL_IN_USE, NO_ROUTE e FAILED: a mesma resposta, sem revelar quem tem conta ou CNPJ.
  throw new HttpError(409, "signup_rejected", GENERIC);
}

async function resendCode(request: Request, body: Record<string, unknown>): Promise<Response> {
  const id = signupId(body);
  const ip = requireIp(request);
  const service = createServiceClient();
  await limited(service, [
    { scope: "ip", value: ip.key, limit: 5, windowSeconds: 3600 },
    { scope: "resend", value: id, limit: 3, windowSeconds: 3600 },
  ]);
  const outcome = await issueSignupCode(signupDeps(service), id);
  if (outcome.status === "CODE_SENT") return jsonResponse(request, 200, { status: "CODE_SENT" });
  if (outcome.status === "RATE_LIMITED")
    throw new HttpError(429, "rate_limited", "Aguarde um minuto para pedir outro código.");
  throw new HttpError(409, "signup_rejected", GENERIC);
}

async function verifyCode(request: Request, body: Record<string, unknown>): Promise<Response> {
  const id = signupId(body);
  const code = typeof body.code === "string" ? body.code.trim() : "";
  if (!SIGNUP_CODE_PATTERN.test(code))
    throw new HttpError(422, "invalid_payload", "Digite o código de 6 dígitos.");
  const ip = requireIp(request);
  const service = createServiceClient();
  await limited(service, [
    { scope: "verify-ip", value: ip.key, limit: 20, windowSeconds: 3600 },
    { scope: "verify", value: id, limit: 10, windowSeconds: 3600 },
  ]);
  const outcome = await verifySignupCode(signupDeps(service), id, code);
  if (outcome.status === "VERIFIED")
    return jsonResponse(request, 200, { status: "VERIFIED", setupToken: outcome.setupToken });
  if (outcome.status === "INVALID")
    return jsonResponse(request, 400, {
      error: { code: "code_invalid", message: "Código incorreto." },
      remaining: outcome.remaining,
    });
  if (outcome.status === "EXPIRED")
    throw new HttpError(410, "code_expired", "O código expirou. Peça um novo.");
  if (outcome.status === "LOCKED")
    throw new HttpError(
      423,
      "code_locked",
      "Muitas tentativas erradas. Comece o cadastro de novo.",
    );
  throw new HttpError(409, "signup_rejected", GENERIC);
}

async function setPassword(request: Request, body: Record<string, unknown>): Promise<Response> {
  const id = signupId(body);
  const token = typeof body.setupToken === "string" ? body.setupToken.toLowerCase() : "";
  if (!SIGNUP_SETUP_TOKEN_PATTERN.test(token))
    throw new HttpError(422, "invalid_payload", "Confira os dados informados.");
  const ip = requireIp(request);
  const service = createServiceClient();
  await limited(service, [
    { scope: "password-ip", value: ip.key, limit: 20, windowSeconds: 3600 },
    { scope: "password", value: id, limit: 5, windowSeconds: 3600 },
  ]);
  const password = typeof body.password === "string" ? body.password : "";
  const outcome = await setSignupPassword(signupDeps(service), id, token, password);
  if (outcome.status === "PROVISIONED")
    return jsonResponse(request, 201, {
      status: "PROVISIONED",
      storeSlug: outcome.storeSlug,
      loginEmail: outcome.loginEmail,
    });
  if (outcome.status === "WEAK_PASSWORD")
    throw new HttpError(
      422,
      "weak_password",
      "A senha precisa ter de 8 a 72 caracteres, com letras e números.",
    );
  if (outcome.status === "INVALID")
    throw new HttpError(410, "setup_expired", "O prazo para criar a senha acabou. Comece de novo.");
  // PHONE_IN_USE e FAILED: a mesma resposta, sem dizer se o número já tem conta.
  throw new HttpError(409, "signup_rejected", GENERIC);
}

function recoveryId(body: Record<string, unknown>): string {
  const id = typeof body.recoveryId === "string" ? body.recoveryId.toLowerCase() : "";
  if (!UUID_PATTERN.test(id))
    throw new HttpError(422, "invalid_payload", "Confira os dados informados.");
  return id;
}

function recoveryPhone(body: Record<string, unknown>): string {
  const phone = normalizeSignupPhone(body.phone);
  if (!phone) throw new HttpError(422, "invalid_payload", "Informe o WhatsApp com DDD.");
  return phone;
}

/** Mesma resposta para número com e sem conta. */
function recoveryResponse(
  request: Request,
  outcome: Awaited<ReturnType<typeof issueRecoveryCode>>,
  status: number,
) {
  if (outcome.status === "CODE_SENT")
    return jsonResponse(request, status, { status: "CODE_SENT", recoveryId: outcome.recoveryId });
  if (outcome.status === "RATE_LIMITED")
    throw new HttpError(429, "rate_limited", "Aguarde um pouco para pedir outro código.");
  if (outcome.status === "DISABLED")
    throw new HttpError(404, "signup_disabled", "Troca de senha pelo WhatsApp indisponível.");
  throw new HttpError(409, "recovery_rejected", "Não foi possível enviar o código. Tente de novo.");
}

async function recoverStart(request: Request, body: Record<string, unknown>): Promise<Response> {
  const captchaSettings = captchaConfig();
  const phone = recoveryPhone(body);
  const ip = requireIp(request);
  const service = createServiceClient();
  await limited(service, [
    { scope: "recover-ip", value: ip.key, limit: 5, windowSeconds: 3600 },
    { scope: "recover-phone", value: phone, limit: 3, windowSeconds: 3600 },
  ]);
  await requireCaptcha(captchaSettings, body.captchaToken, ip.raw);
  const outcome = await issueRecoveryCode(signupDeps(service), crypto.randomUUID(), phone);
  return recoveryResponse(request, outcome, 201);
}

async function recoverResend(request: Request, body: Record<string, unknown>): Promise<Response> {
  const id = recoveryId(body);
  const phone = recoveryPhone(body);
  const ip = requireIp(request);
  const service = createServiceClient();
  await limited(service, [
    { scope: "recover-ip", value: ip.key, limit: 5, windowSeconds: 3600 },
    { scope: "recover-resend", value: id, limit: 3, windowSeconds: 3600 },
  ]);
  const outcome = await issueRecoveryCode(signupDeps(service), id, phone);
  return recoveryResponse(request, outcome, 200);
}

async function recoverVerify(request: Request, body: Record<string, unknown>): Promise<Response> {
  const id = recoveryId(body);
  const code = typeof body.code === "string" ? body.code.trim() : "";
  if (!SIGNUP_CODE_PATTERN.test(code))
    throw new HttpError(422, "invalid_payload", "Digite o código de 6 dígitos.");
  const ip = requireIp(request);
  const service = createServiceClient();
  await limited(service, [
    { scope: "verify-ip", value: ip.key, limit: 20, windowSeconds: 3600 },
    { scope: "recover-verify", value: id, limit: 10, windowSeconds: 3600 },
  ]);
  const outcome = await verifyRecoveryCode(signupDeps(service), id, code);
  if (outcome.status === "VERIFIED")
    return jsonResponse(request, 200, { status: "VERIFIED", setupToken: outcome.setupToken });
  if (outcome.status === "INVALID")
    return jsonResponse(request, 400, {
      error: { code: "code_invalid", message: "Código incorreto." },
      remaining: outcome.remaining,
    });
  if (outcome.status === "EXPIRED")
    throw new HttpError(410, "code_expired", "O código expirou. Peça um novo.");
  if (outcome.status === "LOCKED")
    throw new HttpError(423, "code_locked", "Muitas tentativas erradas. Peça a troca de novo.");
  throw new HttpError(409, "recovery_rejected", "Não foi possível conferir o código.");
}

async function recoverSetPassword(
  request: Request,
  body: Record<string, unknown>,
): Promise<Response> {
  const id = recoveryId(body);
  const token = typeof body.setupToken === "string" ? body.setupToken.toLowerCase() : "";
  if (!SIGNUP_SETUP_TOKEN_PATTERN.test(token))
    throw new HttpError(422, "invalid_payload", "Confira os dados informados.");
  const ip = requireIp(request);
  const service = createServiceClient();
  await limited(service, [
    { scope: "password-ip", value: ip.key, limit: 20, windowSeconds: 3600 },
    { scope: "recover-password", value: id, limit: 5, windowSeconds: 3600 },
  ]);
  const password = typeof body.password === "string" ? body.password : "";
  const outcome = await setRecoveryPassword(signupDeps(service), id, token, password);
  if (outcome.status === "DONE")
    return jsonResponse(request, 200, { status: "DONE", loginEmail: outcome.loginEmail });
  if (outcome.status === "WEAK_PASSWORD")
    throw new HttpError(
      422,
      "weak_password",
      "A senha precisa ter de 8 a 72 caracteres, com letras e números.",
    );
  if (outcome.status === "INVALID")
    throw new HttpError(
      410,
      "setup_expired",
      "O prazo para trocar a senha acabou. Comece de novo.",
    );
  throw new HttpError(409, "recovery_rejected", "Não foi possível trocar a senha. Tente de novo.");
}

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  try {
    requirePost(request);
    const body = parseBody(await readLimitedText(request, MAX_BODY_BYTES));
    const action = body?.action;
    if (action === "complete") return await complete(request);
    if (action === "resend_code" && body) return await resendCode(request, body);
    if (action === "verify_code" && body) return await verifyCode(request, body);
    if (action === "set_password" && body) return await setPassword(request, body);
    if (action === "recover_start" && body) return await recoverStart(request, body);
    if (action === "recover_resend" && body) return await recoverResend(request, body);
    if (action === "recover_verify" && body) return await recoverVerify(request, body);
    if (action === "recover_set_password" && body) return await recoverSetPassword(request, body);
    if (action !== undefined && action !== "signup")
      throw new HttpError(422, "invalid_payload", "Confira os dados informados.");
    return await signup(request, body);
  } catch (error) {
    return errorResponse(request, error);
  }
});
