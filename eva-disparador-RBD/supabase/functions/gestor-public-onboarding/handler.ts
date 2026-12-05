// Autocadastro público (frente L8).
//
// - A empresa sai do domínio da página (cabeçalho Origin, que o navegador não
//   deixa a página trocar), comparado com config.domains (kind ONBOARDING) do
//   tenant ACTIVE no banco; nunca de um organizationId enviado no corpo.
// - O tenant precisa do módulo public_onboarding.
// - Limite por IP, por telefone e um teto por empresa (migration
//   202610180030_public_entry_limits), gravando só HMAC com pepper. O IP vem
//   de cf-connecting-ip ou do fim de x-forwarded-for (ver clientIp); sem IP
//   confiável, recusa.
// - Consentimento do aviso de privacidade gravado junto do interesse.
// - CAPTCHA: ponto de integração pronto e desligado por padrão
//   (GESTOR_PUBLIC_ONBOARDING_CAPTCHA_PROVIDER vazio). Provedor a escolher.
// - Toda recusa devolve mensagem genérica: não diz se o módulo está ligado
//   nem se o CAPTCHA falhou. Exceção aceita: o 429 do limite por telefone ou
//   por empresa só acontece num domínio de autocadastro válido, então revela
//   que ele existe; isso já é público (os domínios saem no tenant-runtime).
//
// Arquivo sem imports remotos para os testes rodarem sem rede.
import { encryptJson, sha256 } from "../_shared/gestor/crypto.ts";
import { hmacSha256 } from "../_shared/gestor/hmac.ts";
import { jsonResponse, requestId } from "../_shared/gestor/http.ts";

export const PUBLIC_ONBOARDING_MAX_BODY_BYTES = 16_000;
export const OFFER_CODES = ["FUNERAL_ONLY", "TELEMEDICINE_ONLY", "COMBO"] as const;
type OfferCode = (typeof OFFER_CODES)[number];

/** Versão do aviso de privacidade quando não configurada: marca clara de pendência. */
export const PRIVACY_NOTICE_VERSION_PENDING = "PENDENTE-DEFINICAO-JURIDICA";

export const GENERIC_REJECTION =
  "Não foi possível concluir o cadastro. Tente novamente mais tarde.";
export const INVALID_DATA = "Confira os dados informados e tente novamente.";
export const RATE_LIMITED = "Muitas tentativas. Aguarde alguns minutos e tente novamente.";

export type CaptchaProvider = "turnstile" | "hcaptcha";
const CAPTCHA_VERIFY_URLS: Record<CaptchaProvider, string> = {
  turnstile: "https://challenges.cloudflare.com/turnstile/v0/siteverify",
  hcaptcha: "https://api.hcaptcha.com/siteverify",
};

export type SubmitResult =
  | { status: "CREATED"; onboardingId: string }
  | { status: "RATE_LIMITED" }
  | {
      status: "UNAVAILABLE";
    };

export type PublicOnboardingDependencies = {
  env: { get(name: string): string | undefined };
  /** Chama gestor.public_onboarding_submit(input jsonb). */
  submit: (input: Record<string, unknown>) => Promise<SubmitResult>;
  /** Verificação do CAPTCHA no provedor; padrão: POST no siteverify. */
  verifyCaptcha?: (input: {
    provider: CaptchaProvider;
    secret: string;
    token: string;
    remoteIp: string | null;
  }) => Promise<boolean>;
  now?: () => Date;
};

export type OnboardingPayload = {
  fullName: string;
  phone: string;
  email: string | null;
  offerCode: OfferCode;
  referralCode: string | null;
  captchaToken: string | null;
  marketingAccepted: boolean;
};

const EMAIL_PATTERN = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;
const REFERRAL_PATTERN = /^[A-Za-z0-9_-]{1,64}$/;

export function normalizePhone(value: string): string {
  return value.replace(/\D/g, "");
}

/** Valida o corpo; null quando inválido. O aviso de privacidade é obrigatório. */
export function parseOnboardingPayload(raw: unknown): OnboardingPayload | null {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return null;
  const body = raw as Record<string, unknown>;
  if (body.privacyAccepted !== true) return null;
  const fullName =
    typeof body.fullName === "string" ? body.fullName.trim().replace(/\s+/g, " ") : "";
  if (fullName.length < 3 || fullName.length > 160) return null;
  const phone = typeof body.phone === "string" ? normalizePhone(body.phone) : "";
  if (phone.length < 10 || phone.length > 13) return null;
  let email: string | null = null;
  if (body.email !== undefined && body.email !== null && body.email !== "") {
    if (typeof body.email !== "string") return null;
    email = body.email.trim().toLowerCase();
    if (email.length > 254 || !EMAIL_PATTERN.test(email)) return null;
  }
  if (!(OFFER_CODES as readonly string[]).includes(String(body.offerCode))) return null;
  let referralCode: string | null = null;
  if (body.referralCode !== undefined && body.referralCode !== null && body.referralCode !== "") {
    if (typeof body.referralCode !== "string" || !REFERRAL_PATTERN.test(body.referralCode.trim())) {
      return null;
    }
    referralCode = body.referralCode.trim();
  }
  const captchaToken =
    typeof body.captchaToken === "string" &&
    body.captchaToken.length > 0 &&
    body.captchaToken.length <= 4096
      ? body.captchaToken
      : null;
  return {
    fullName,
    phone,
    email,
    offerCode: body.offerCode as OfferCode,
    referralCode,
    captchaToken,
    marketingAccepted: body.marketingAccepted === true,
  };
}

const HOSTNAME_PATTERN = /^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)*$/;

/** Domínio da página que chamou (Origin); null sem Origin válido. */
export function originHostname(request: Request): string | null {
  const origin = request.headers.get("origin");
  if (!origin) return null;
  try {
    const hostname = new URL(origin).hostname.toLowerCase();
    return hostname.length <= 253 && HOSTNAME_PATTERN.test(hostname) ? hostname : null;
  } catch {
    return null;
  }
}

const IPV4_PATTERN = /^(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(\.(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)){3}$/;

/**
 * Chave do limite para um IP. IPv4 inteiro; IPv6 reduzido ao prefixo /64 (um
 * mesmo cliente costuma ter o /64 inteiro e poderia trocar de endereço a cada
 * pedido). IPv4 embutido em IPv6 (::ffff:a.b.c.d) vira o IPv4. null quando o
 * valor não é um IP.
 */
export function ipRateKey(value: string): string | null {
  const candidate = value.trim().toLowerCase();
  if (IPV4_PATTERN.test(candidate)) return `v4:${candidate}`;
  if (candidate.length > 45 || !/^[0-9a-f:.]+$/.test(candidate) || !candidate.includes(":")) {
    return null;
  }
  const mapped = /^(?:0{0,4}:){0,5}:?ffff:(\d+\.\d+\.\d+\.\d+)$/.exec(candidate);
  if (mapped) return IPV4_PATTERN.test(mapped[1]!) ? `v4:${mapped[1]}` : null;
  if (candidate.includes(".")) return null;
  const halves = candidate.split("::");
  if (halves.length > 2) return null;
  const head = halves[0] ? halves[0].split(":") : [];
  const tail = halves.length === 2 && halves[1] ? halves[1].split(":") : [];
  const missing = 8 - head.length - tail.length;
  if (halves.length === 1 ? missing !== 0 : missing < 1) return null;
  const groups = [
    ...head,
    ...new Array<string>(halves.length === 2 ? missing : 0).fill("0"),
    ...tail,
  ];
  if (groups.some((group) => !/^[0-9a-f]{1,4}$/.test(group))) return null;
  return `v6:${groups
    .slice(0, 4)
    .map((group) => group.padStart(4, "0"))
    .join(":")}::/64`;
}

export type ClientIp = { raw: string; key: string };

/**
 * IP do cliente para o limite, sem aceitar valor que o próprio cliente escolhe:
 * 1. cf-connecting-ip: o Cloudflare, que fica na frente do Supabase, sempre
 *    sobrescreve esse cabeçalho.
 * 2. Senão, x-forwarded-for lido da DIREITA: cada proxy acrescenta no fim e o
 *    começo é o que o cliente mandou. trustedProxyHops (env
 *    GESTOR_PUBLIC_ONBOARDING_TRUSTED_PROXY_HOPS, padrão 0, até 5) diz quantos
 *    proxies nossos acrescentam valores depois do IP real.
 * x-real-ip não é usado (não há garantia de que o gateway o sobrescreva).
 * null quando não há IP confiável.
 */
export function clientIp(request: Request, trustedProxyHops = 0): ClientIp | null {
  const cloudflare = request.headers.get("cf-connecting-ip")?.trim();
  if (cloudflare) {
    const key = ipRateKey(cloudflare);
    if (key) return { raw: cloudflare, key };
  }
  const forwarded = (request.headers.get("x-forwarded-for") ?? "")
    .split(",")
    .map((value) => value.trim())
    .filter((value) => value.length > 0);
  const hops = Number.isInteger(trustedProxyHops) ? Math.max(0, Math.min(trustedProxyHops, 5)) : 0;
  const raw = forwarded[forwarded.length - 1 - hops];
  if (!raw) return null;
  const key = ipRateKey(raw);
  return key ? { raw, key } : null;
}

export function interestedProducts(offerCode: OfferCode): string[] {
  if (offerCode === "COMBO") return ["FUNERAL", "TELEMEDICINE"];
  return offerCode === "FUNERAL_ONLY" ? ["FUNERAL"] : ["TELEMEDICINE"];
}

function integerEnv(value: string | undefined, fallback: number): number {
  const parsed = Number(value);
  return Number.isInteger(parsed) && parsed > 0 ? parsed : fallback;
}

function hopsEnv(value: string | undefined): number {
  const parsed = Number(value ?? "0");
  return Number.isInteger(parsed) && parsed >= 0 && parsed <= 5 ? parsed : 0;
}

export function captchaProvider(value: string | undefined): CaptchaProvider | "OFF" | "INVALID" {
  const normalized = value?.trim().toLowerCase() ?? "";
  if (normalized === "" || normalized === "none" || normalized === "off") return "OFF";
  return normalized === "turnstile" || normalized === "hcaptcha" ? normalized : "INVALID";
}

export async function defaultVerifyCaptcha(input: {
  provider: CaptchaProvider;
  secret: string;
  token: string;
  remoteIp: string | null;
}): Promise<boolean> {
  const form = new URLSearchParams({ secret: input.secret, response: input.token });
  if (input.remoteIp) form.set("remoteip", input.remoteIp);
  const response = await fetch(CAPTCHA_VERIFY_URLS[input.provider], {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: form,
    signal: AbortSignal.timeout(5000),
  });
  if (!response.ok) return false;
  const body = (await response.json()) as { success?: unknown };
  return body.success === true;
}

const noStore = { "cache-control": "no-store" };

function reject(status: number, message: string, id: string): Response {
  return jsonResponse(
    {
      error: { code: status === 429 ? "RATE_LIMITED" : "REQUEST_REJECTED", message, requestId: id },
    },
    status,
    noStore,
  );
}

export function createPublicOnboardingHandler(dependencies: PublicOnboardingDependencies) {
  const now = dependencies.now ?? (() => new Date());
  const verifyCaptcha = dependencies.verifyCaptcha ?? defaultVerifyCaptcha;

  return async (request: Request): Promise<Response> => {
    const id = requestId(request);
    if (request.method === "OPTIONS") return jsonResponse({}, 204);
    if (request.method !== "POST") return jsonResponse({ error: "method_not_allowed" }, 405);

    try {
      const { env } = dependencies;
      const encryptionKey = env.get("GESTOR_DATA_ENCRYPTION_KEY");
      const pepper = env.get("GESTOR_PUBLIC_PAYMENT_SECURITY_PEPPER");
      const captcha = captchaProvider(env.get("GESTOR_PUBLIC_ONBOARDING_CAPTCHA_PROVIDER"));
      const captchaSecret = env.get("GESTOR_PUBLIC_ONBOARDING_CAPTCHA_SECRET");
      // Configuração incompleta: recusa (fail closed), sem dizer o motivo.
      if (
        !encryptionKey ||
        !pepper ||
        captcha === "INVALID" ||
        (captcha !== "OFF" && !captchaSecret)
      ) {
        return reject(503, GENERIC_REJECTION, id);
      }

      const hostname = originHostname(request);
      if (!hostname) return reject(400, GENERIC_REJECTION, id);

      const declaredLength = Number(request.headers.get("content-length") ?? "0");
      if (declaredLength > PUBLIC_ONBOARDING_MAX_BODY_BYTES) return reject(413, INVALID_DATA, id);
      const text = await request.text();
      if (new TextEncoder().encode(text).byteLength > PUBLIC_ONBOARDING_MAX_BODY_BYTES) {
        return reject(413, INVALID_DATA, id);
      }
      let raw: unknown = null;
      try {
        raw = JSON.parse(text);
      } catch {
        raw = null;
      }
      const payload = parseOnboardingPayload(raw);
      if (!payload) return reject(422, INVALID_DATA, id);

      // Sem IP confiável não há como limitar: recusa, em vez de juntar todo
      // mundo num balde só (que travaria o cadastro de todos).
      const ip = clientIp(request, hopsEnv(env.get("GESTOR_PUBLIC_ONBOARDING_TRUSTED_PROXY_HOPS")));
      if (!ip) return reject(400, GENERIC_REJECTION, id);
      if (captcha !== "OFF") {
        const passed =
          payload.captchaToken !== null &&
          (await verifyCaptcha({
            provider: captcha,
            secret: captchaSecret!,
            token: payload.captchaToken,
            remoteIp: ip.raw,
          }).catch(() => false));
        if (!passed) return reject(400, GENERIC_REJECTION, id);
      }

      const encoder = new TextEncoder();
      const ipHash = await hmacSha256(pepper, encoder.encode(`public-entry:ip:${ip.key}`));
      const phoneHash = await hmacSha256(
        pepper,
        encoder.encode(`public-entry:phone:${payload.phone}`),
      );
      const userAgent = request.headers.get("user-agent");
      const grantedAt = now().toISOString();

      const result = await dependencies.submit({
        hostname,
        ipHash,
        phoneHash,
        ipLimit: integerEnv(env.get("GESTOR_PUBLIC_ONBOARDING_IP_LIMIT"), 20),
        phoneLimit: integerEnv(env.get("GESTOR_PUBLIC_ONBOARDING_PHONE_LIMIT"), 3),
        // Teto por empresa (sugestão, não valor do cliente): vale mesmo que
        // alguém troque de IP e de telefone a cada pedido.
        orgLimit: integerEnv(env.get("GESTOR_PUBLIC_ONBOARDING_ORG_LIMIT"), 200),
        windowSeconds: integerEnv(env.get("GESTOR_PUBLIC_ONBOARDING_WINDOW_SECONDS"), 3600),
        customerName: payload.fullName,
        contactMasked: `***${payload.phone.slice(-4)}`,
        encryptedContact: await encryptJson(
          { phone: payload.phone, email: payload.email },
          encryptionKey,
        ),
        interestedProducts: interestedProducts(payload.offerCode),
        offerCode: payload.offerCode,
        referralCode: payload.referralCode,
        // HMAC com pepper: telefone tem poucas combinações e um SHA-256 puro
        // seria revertido por tentativa. Ninguém lê este campo hoje.
        contactHash: await hmacSha256(
          pepper,
          encoder.encode(`public-entry:contact:${payload.phone}`),
        ),
        requestId: id,
        consent: {
          type: "PRIVACY_NOTICE",
          status: "GRANTED",
          version:
            env.get("GESTOR_PUBLIC_ONBOARDING_PRIVACY_NOTICE_VERSION")?.trim() ||
            PRIVACY_NOTICE_VERSION_PENDING,
          legalBasis: "CONSENT",
          grantedAt,
          commercialCommunication: payload.marketingAccepted ? "GRANTED" : "NOT_GRANTED",
          evidence: {
            channel: "PUBLIC_ONBOARDING",
            hostname,
            ipHash,
            userAgentHash: userAgent ? await sha256(userAgent.slice(0, 512)) : null,
            captcha,
            requestId: id,
          },
        },
      });

      if (result.status === "RATE_LIMITED") return reject(429, RATE_LIMITED, id);
      if (result.status !== "CREATED") return reject(400, GENERIC_REJECTION, id);

      return jsonResponse(
        {
          onboardingId: result.onboardingId,
          nextUrl: `/onboarding/${result.onboardingId}`,
          requestId: id,
        },
        201,
        noStore,
      );
    } catch {
      // Sem detalhes e sem dados pessoais no log.
      return reject(500, GENERIC_REJECTION, id);
    }
  };
}
