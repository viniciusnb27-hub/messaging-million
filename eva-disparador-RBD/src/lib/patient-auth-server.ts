import { randomInt } from "node:crypto";
import { isIP } from "node:net";
import { createClient, type User } from "@supabase/supabase-js";
import { isValidCpf } from "./patient-plan-selection";
import {
  normalizePatientCompanyCnpj,
  normalizePatientCompanyDeclaration,
} from "./patient-company-reference";
import { lookupPatientCompanyReference } from "./patient-company-lookup-server";
import {
  hashBrowserToken,
  isPatientPin,
  newBrowserToken,
  openNativeSession,
  patientAuthDigest,
  sealNativeSession,
  type NativePatientSession,
} from "./patient-auth-crypto";
import { isTrivialPatientPin } from "./patient-pin-policy";
import { PATIENT_PRIVACY_POLICY } from "./patient-privacy-policy";
import { PATIENT_TERMS_OF_USE } from "./patient-terms-of-use";
import { configuredPatientHost, EVA_PATIENT_HOST } from "./patient-host";
import { patientWhatsAppPhone } from "./patient-phone-format";

const PREFIX = "/api/patient-auth";
// Pré-cadastro do site (30/10): o formulário de www.mobimedical.com.br faz o mesmo cadastro do
// portal chamando estas rotas direto. Para o navegador é o mesmo site (mobimedical.com.br), então
// os cookies __Host- (HttpOnly, SameSite=Strict) do app são gravados e a pessoa chega ao portal
// já logada. Só esta origem, só no host de produção, só estas rotas e só com sec-fetch-site
// same-site (ou ausente, Safari antigo); todo o resto continua exigindo a origem do próprio portal.
export const PATIENT_SITE_SIGNUP_ORIGIN = "https://www.mobimedical.com.br";
export const PATIENT_SITE_SIGNUP_PATHS: ReadonlySet<string> = new Set([
  "/registration/start",
  "/registration/complete",
  "/pin",
  // O botão "Criar PIN e entrar" também aceita a Política e os Termos (versão e hash exatos).
  "/privacy/accept",
  "/terms/accept",
  // Funil anônimo do site (20261101500000): uma etapa por chamada, sem cookie nem dado pessoal.
  "/site/funnel",
]);
const SITE_FUNNEL_KEYS: ReadonlySet<string> = new Set([
  "visit",
  "event",
  "path",
  "step",
  "audience",
  "device",
  "utmSource",
  "utmMedium",
  "utmCampaign",
  "utmContent",
  "fromAdClick",
]);
const TRUST = "__Host-eva-patient-trust";
const BROWSER = "__Host-eva-patient-browser";
const CHALLENGE = "__Host-eva-patient-challenge";
const INITIAL_ACCESS = "__Host-eva-patient-initial-access";
const REGISTRATION = "__Host-eva-patient-registration";
const REGISTRATION_IDENTITY = "__Host-eva-patient-registration-identity";
const PHONE_ENROLL = "__Host-eva-patient-phone-enroll";
const PHONE_CHANGE = "__Host-eva-patient-phone-change";
const RPC = new Set([
  "eva_clinic_patient_self_context",
  "eva_patient_portal_self_registration_status",
  "eva_clinic_patient_readiness",
  "eva_client_health_snapshot",
  "eva_client_payment_snapshot",
  "eva_clinic_appointment_request",
  "eva_patient_plan_self_context",
  "eva_patient_plan_financial_context",
  "eva_patient_plan_dependent_slot_assign",
  "eva_patient_plan_change_context",
  "eva_patient_plan_change_request",
  "eva_patient_plan_change_cancel",
  "eva_patient_plan_upgrade_context",
  "eva_patient_plan_annual_context",
  "eva_patient_plan_dependent_slot_remove",
  "eva_patient_plan_dependent_remove_context",
  "eva_patient_clinic_paid_prepare",
  "eva_patient_clinic_paid_status",
  "eva_patient_plan_resume",
  "eva_patient_plan_identity_confirm",
  "eva_patient_plan_claim_dependent",
  "eva_patient_clinic_trial_eligibility",
  "eva_patient_clinic_trial_prepare",
  "eva_patient_clinic_trial_status",
  // First free consultation at the end of the portal sign-up (20261028100000).
  "eva_patient_clinic_trial_signup_grant",
  "eva_patient_privacy_policy_status",
  "eva_patient_terms_status",
  "eva_patient_plan_contract_terms",
  "eva_patient_plan_cancellation_quote",
  "eva_patient_sales_proposals",
  "eva_patient_sales_proposal_accept",
  "eva_patient_postpaid_lives",
  "eva_patient_postpaid_life_add",
  "eva_patient_postpaid_life_remove",
  "eva_clinic_paid_consultation_context",
  "eva_clinic_session_package_context",
  "eva_clinic_session_package_refund",
  "eva_clinic_session_slot_request",
  "eva_clinic_session_cancel",
  "eva_patient_consultation_history",
]);
const FUNCTIONS = new Set([
  "eva-clinic-emergency-session",
  "eva-clinic-catalog",
  "eva-clinic-appointment",
  "eva-patient-plan-checkout",
]);
type Options = {
  env?: NodeJS.ProcessEnv;
  fetchImpl?: typeof fetch;
  /** Work that must not delay the response (tests await it). */
  defer?: (task: Promise<void>) => void;
  /**
   * Server-side only: RPCs the mobile BFF adds for its own dedicated routes
   * (account deletion, push device). Never reachable from a /proxy body.
   */
  additionalRpc?: ReadonlySet<string>;
};

/**
 * The patient's IP, read only from the ingress header named in
 * EVA_PATIENT_AUTH_TRUSTED_IP_HEADER (production: x-real-ip, which the edge
 * Traefik overwrites with the TCP peer). A missing, listed or malformed value
 * is null: callers then use the shared "unknown" budget instead of letting a
 * forged value open a fresh one.
 */
export function trustedPatientClientIp(request: Request, env: NodeJS.ProcessEnv): string | null {
  const header = env.EVA_PATIENT_AUTH_TRUSTED_IP_HEADER?.trim();
  if (!header) return null;
  const value = (request.headers.get(header) ?? "").trim().toLowerCase();
  return value.length <= 45 && isIP(value) ? value : null;
}
type RecordValue = Record<string, unknown>;
class AuthFailure extends Error {
  constructor(
    public status: number,
    public code: string,
  ) {
    super(code);
  }
}
// A refused RPC or Edge call carries a stable business code ("raise exception
// 'patient_postpaid_lives_full'" or HttpError "clinic_benefit_unavailable").
// Only that code crosses to the browser, so the portal can say what to do;
// anything else, including a missing RPC, stays patient_operation_failed.
const PATIENT_BUSINESS_ERROR = /^(?:patient|sales|clinic|postpaid)_[a-z0-9_]{3,80}$/;
async function patientBusinessErrorCode(upstream: Response) {
  try {
    const body = (await upstream.json()) as RecordValue | null;
    const nested = body?.error;
    const candidate =
      typeof body?.message === "string"
        ? body.message
        : typeof nested === "string"
          ? nested
          : nested && typeof nested === "object"
            ? (nested as RecordValue).code
            : null;
    if (typeof candidate === "string" && PATIENT_BUSINESS_ERROR.test(candidate)) return candidate;
  } catch {
    // Not JSON: fall through to the neutral code.
  }
  return "patient_operation_failed";
}

function rawCookie(request: Request, name: string): string | null {
  const values = (request.headers.get("cookie") ?? "")
    .split(";")
    .map((value) => value.trim())
    .filter((value) => value.startsWith(`${name}=`));
  return values.length === 1 ? values[0].slice(name.length + 1) : null;
}
function cookie(request: Request, name: string): string | null {
  const value = rawCookie(request, name);
  return value !== null && /^[A-Za-z0-9_-]{43}$/.test(value) ? value : null;
}
// A denied resend (cooldown/quota) inserts no challenge row. Keeping the most
// recent tokens, newest first, lets the code already delivered still verify.
// Every request prepends a fresh token, so the cookie never reveals eligibility.
const CHALLENGE_TOKENS = 5;
function challengeTokens(request: Request): string[] {
  const tokens = rawCookie(request, CHALLENGE)?.split(".") ?? [];
  return tokens.length <= CHALLENGE_TOKENS &&
    tokens.every((token) => /^[A-Za-z0-9_-]{43}$/.test(token))
    ? tokens
    : [];
}
function setCookie(name: string, value: string, age: number): string {
  return `${name}=${value}; Max-Age=${age}; Path=/; Secure; HttpOnly; SameSite=Strict`;
}
function publicUser(user: User) {
  return {
    id: user.id,
    fullName: String(user.user_metadata?.full_name ?? ""),
    user_metadata: { full_name: String(user.user_metadata?.full_name ?? "") },
  };
}
function isUuid(value: unknown): value is string {
  return typeof value === "string" && /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(value);
}
function nativeSessionId(token: string): string {
  const payload = JSON.parse(Buffer.from(token.split(".")[1], "base64url").toString("utf8"));
  if (typeof payload.session_id !== "string" || !/^[0-9a-f-]{36}$/i.test(payload.session_id))
    throw new AuthFailure(401, "authentication_required");
  return payload.session_id;
}

async function readBody(request: Request): Promise<string> {
  if (Number(request.headers.get("content-length") ?? 0) > 16_384 || !request.body)
    throw new AuthFailure(400, "invalid_request");
  const reader = request.body.getReader();
  const chunks: Uint8Array[] = [];
  let size = 0;
  try {
    while (true) {
      const part = await reader.read();
      if (part.done) break;
      size += part.value.byteLength;
      if (size > 16_384) {
        await reader.cancel();
        throw new AuthFailure(400, "invalid_request");
      }
      chunks.push(part.value);
    }
    return Buffer.concat(chunks).toString("utf8");
  } finally {
    reader.releaseLock();
  }
}

// Registration answers the browser neutrally, so the operator needs the reason in
// the server log: path and a fixed code only, never the body, CPF, phone or token.
function logRegistrationFailure(path: string, code: string) {
  console.warn(JSON.stringify({ event: "patient_registration_failure", path, code }));
}

/** Patient-only BFF: native Auth credentials never leave this server. */
export async function createPatientAuthResponse(
  request: Request,
  options: Options = {},
): Promise<Response> {
  const env = options.env ?? process.env;
  // One exact host from the runtime env (EVA_PATIENT_HOST); production by default.
  const patientHost = configuredPatientHost(env);
  const patientOrigin = `https://${patientHost}`;
  const clientIp = trustedPatientClientIp(request, env);
  const fetchImpl = options.fetchImpl ?? fetch;
  const defer = options.defer ?? ((task: Promise<void>) => void task.catch(() => undefined));
  const url = new URL(request.url);
  const path = url.pathname.slice(PREFIX.length);
  const cookies: string[] = [];
  // The site's pre-registration (see PATIENT_SITE_SIGNUP_ORIGIN): CORS with credentials for
  // this exact origin and these routes only. Anything else gets no CORS header at all.
  const siteSignup =
    patientHost === EVA_PATIENT_HOST &&
    request.headers.get("origin") === PATIENT_SITE_SIGNUP_ORIGIN &&
    // Safari before 16.4 sends no sec-fetch-site; the exact Origin and CORS still hold (same
    // rule as the portal's own origin, which also accepts the header missing).
    [null, "same-site"].includes(request.headers.get("sec-fetch-site")) &&
    PATIENT_SITE_SIGNUP_PATHS.has(path);
  const corsHeaders: Record<string, string> = siteSignup
    ? {
        "access-control-allow-origin": PATIENT_SITE_SIGNUP_ORIGIN,
        "access-control-allow-credentials": "true",
      }
    : {};
  const respond = (body: unknown, status = 200) => {
    const headers = new Headers({
      "cache-control": "no-store, max-age=0",
      pragma: "no-cache",
      "content-type": "application/json",
      "x-content-type-options": "nosniff",
      vary: "Cookie, Origin",
      ...corsHeaders,
    });
    cookies.forEach((value) => headers.append("set-cookie", value));
    return new Response(JSON.stringify(body), { status, headers });
  };
  if (
    (request.headers.get("host") ?? url.host) !== patientHost ||
    !(
      url.protocol === "https:" ||
      (url.protocol === "http:" &&
        request.headers.get("host") === patientHost &&
        request.headers.get("x-forwarded-proto") === "https")
    )
  )
    return respond({ error: "not_found" }, 404);
  if (env.EVA_PATIENT_AUTH_ENABLED !== "true")
    return path === "/session" && request.method === "GET"
      ? respond({ enabled: false, state: "anonymous" })
      : respond({ error: "not_found" }, 404);
  // CORS preflight of the site's pre-registration: a JSON POST, nothing else.
  if (request.method === "OPTIONS") {
    if (!siteSignup || request.headers.get("access-control-request-method") !== "POST")
      return respond({ error: "method_not_allowed" }, 405);
    return new Response(null, {
      status: 204,
      headers: {
        ...corsHeaders,
        "access-control-allow-methods": "POST",
        "access-control-allow-headers": "content-type",
        "access-control-max-age": "600",
        "cache-control": "no-store, max-age=0",
        vary: "Origin",
      },
    });
  }
  if (
    request.method !== "POST" &&
    !(["/session", "/first-access/session"].includes(path) && request.method === "GET")
  )
    return respond({ error: "method_not_allowed" }, 405);
  if (
    request.method === "POST" &&
    !siteSignup &&
    (request.headers.get("origin") !== patientOrigin ||
      ![null, "same-origin"].includes(request.headers.get("sec-fetch-site")))
  ) {
    if (path.startsWith("/registration/")) logRegistrationFailure(path, "origin_denied");
    return respond({ error: "origin_denied" }, 403);
  }
  try {
    const supabaseUrl = env.SUPABASE_URL ?? env.VITE_SUPABASE_URL;
    const publicKey =
      env.EVA_PATIENT_AUTH_PUBLISHABLE_KEY ??
      env.SUPABASE_PUBLISHABLE_KEY ??
      env.VITE_SUPABASE_PUBLISHABLE_KEY ??
      env.SUPABASE_ANON_KEY;
    const serviceKey = env.EVA_PATIENT_AUTH_SERVICE_KEY ?? env.SUPABASE_SERVICE_ROLE_KEY;
    const pepper = env.EVA_PATIENT_AUTH_PEPPER ?? "";
    const encryptionKey = env.EVA_PATIENT_AUTH_ENCRYPTION_KEY ?? "";
    if (
      !supabaseUrl ||
      !publicKey ||
      !serviceKey ||
      pepper.length < 32 ||
      !/^[A-Za-z0-9+/]{43}=$/.test(encryptionKey)
    )
      throw new AuthFailure(503, "patient_auth_unavailable");
    const digest = (purpose: string, value: string) => patientAuthDigest(pepper, purpose, value);
    let body: RecordValue = {};
    if (request.method === "POST") {
      if (!request.headers.get("content-type")?.toLowerCase().startsWith("application/json"))
        throw new AuthFailure(400, "invalid_request");
      const raw = await readBody(request);
      try {
        body = JSON.parse(raw);
      } catch {
        throw new AuthFailure(400, "invalid_request");
      }
      if (!body || typeof body !== "object" || Array.isArray(body))
        throw new AuthFailure(400, "invalid_request");
    }
    const sdkOptions = {
      auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
      global: {
        fetch: (async (input: RequestInfo | URL, init: RequestInit = {}) => {
          try {
            return await fetchImpl(input, {
              ...init,
              signal: init.signal ?? AbortSignal.timeout(15_000),
            });
          } catch {
            // Auth's SDK logs thrown fetch errors. Replace transport details
            // with an inert failure response; never log credentials or PII.
            return Response.json(
              { message: "patient_auth_transport_unavailable" },
              { status: 503 },
            );
          }
        }) as typeof fetch,
      },
    };
    const auth = createClient(supabaseUrl, publicKey, sdkOptions);
    // Server-only authority; modern secret keys are API keys, not user JWTs.
    const serviceHeaders = {
      apikey: serviceKey,
      ...(!serviceKey.startsWith("sb_secret_") ? { authorization: `Bearer ${serviceKey}` } : {}),
      "content-type": "application/json",
    };
    if (path === "/site/funnel") {
      // Só o site chega aqui (siteSignup acima). A EVA confere cada campo de novo e descarta
      // o excedente por visita e por dia; o site nunca espera esta resposta.
      if (!siteSignup || Object.keys(body).some((key) => !SITE_FUNNEL_KEYS.has(key)))
        throw new AuthFailure(400, "invalid_request");
      const upstream = await fetchImpl(`${supabaseUrl}/rest/v1/rpc/eva_site_funnel_record`, {
        method: "POST",
        headers: serviceHeaders,
        body: JSON.stringify({ p_event: body }),
        redirect: "error",
        signal: AbortSignal.timeout(5_000),
      });
      if (upstream.status === 400) throw new AuthFailure(400, "invalid_request");
      if (!upstream.ok) throw new AuthFailure(503, "site_funnel_unavailable");
      return respond({ ok: true });
    }
    if (path.startsWith("/first-access/")) {
      const action = path.slice("/first-access/".length);
      if (!["redeem", "session", "pin", "unlock", "logout"].includes(action))
        throw new AuthFailure(404, "not_found");
      const browser = cookie(request, BROWSER) ?? (action === "redeem" ? newBrowserToken() : null);
      const binding = browser ? digest("limited-first-access-cookie", browser) : "";
      const initialValues = (request.headers.get("cookie") ?? "")
        .split(";")
        .map((value) => value.trim())
        .filter((value) => value.startsWith(`${INITIAL_ACCESS}=`));
      let capability: string | null = null;
      if (browser && initialValues.length === 1) {
        const sealed = initialValues[0].slice(INITIAL_ACCESS.length + 1);
        try {
          if (sealed.length > 1600 || !/^[A-Za-z0-9_.-]+$/.test(sealed))
            throw new Error("invalid_initial_access");
          const opened = openNativeSession(sealed, encryptionKey, binding);
          if (
            opened.refresh_token !== "limited-first-access-only" ||
            opened.expires_at <= Date.now() / 1000
          )
            throw new Error("invalid_initial_access");
          capability = opened.access_token;
        } catch {
          capability = null;
        }
      }
      const edge = async (payload: RecordValue): Promise<RecordValue> => {
        const response = await fetchImpl(`${supabaseUrl}/functions/v1/eva-patient-clinic-handoff`, {
          method: "POST",
          headers: { ...serviceHeaders, origin: patientOrigin },
          body: JSON.stringify(payload),
          signal: AbortSignal.timeout(15_000),
        });
        if (!response.ok) throw new AuthFailure(503, "patient_auth_unavailable");
        const data: unknown = await response.json();
        if (!data || typeof data !== "object" || Array.isArray(data))
          throw new AuthFailure(503, "patient_auth_unavailable");
        return data as RecordValue;
      };
      if (action === "redeem") {
        if (
          typeof body.challenge !== "string" ||
          !/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\.[A-Za-z0-9_-]{43}$/i.test(
            body.challenge,
          ) ||
          typeof body.cpf !== "string" ||
          !/^\d{11}$/.test(body.cpf)
        )
          throw new AuthFailure(400, "invalid_request");
        const redeemed = await edge({
          action: "confirm_initial_identity",
          challenge: body.challenge,
          cpf: body.cpf,
        });
        if (
          typeof redeemed.handoffToken !== "string" ||
          !/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\.[A-Za-z0-9_-]{43}$/i.test(
            redeemed.handoffToken,
          )
        )
          throw new AuthFailure(401, "authentication_required");
        capability = redeemed.handoffToken;
        // Redemption is one-shot. Retain the opaque limited capability even if
        // the subsequent read is interrupted; the Edge rechecks the real TTL.
        if (browser)
          cookies.push(
            setCookie(BROWSER, browser, 30 * 86400),
            setCookie(
              INITIAL_ACCESS,
              sealNativeSession(
                {
                  access_token: capability,
                  refresh_token: "limited-first-access-only",
                  expires_at: Date.now() / 1000 + 7200,
                },
                encryptionKey,
                binding,
              ),
              7200,
            ),
          );
      }
      if (action === "logout") {
        cookies.push(setCookie(INITIAL_ACCESS, "", 0));
        if (capability) await edge({ action: "initial_logout", challenge: capability });
        return respond({ state: "unavailable", limited: true });
      }
      if (!capability || !browser) {
        if (action === "session") return respond({ state: "unavailable", limited: true });
        throw new AuthFailure(401, "authentication_required");
      }
      let payload: RecordValue = { action: "initial_session", challenge: capability };
      if (action === "pin") {
        if (
          !isPatientPin(body.pin) ||
          body.pin !== body.confirmation ||
          body.consentAccepted !== true ||
          typeof body.fullName !== "string" ||
          body.fullName.trim().length < 3 ||
          body.fullName.trim().length > 120
        )
          throw new AuthFailure(400, "invalid_request");
        payload = {
          action: "initial_pin",
          challenge: capability,
          fullName: body.fullName.trim(),
          pin: body.pin,
          confirmation: body.confirmation,
          consentAccepted: true,
        };
      } else if (action === "unlock") {
        if (!isPatientPin(body.pin)) throw new AuthFailure(400, "invalid_request");
        payload = { action: "initial_unlock", challenge: capability, pin: body.pin };
      }
      const result = await edge(payload);
      if (
        result.state !== "onboarding" ||
        result.limited !== true ||
        typeof result.expiresAt !== "string"
      ) {
        if (action === "session") return respond({ state: "unavailable", limited: true });
        throw new AuthFailure(401, "authentication_required");
      }
      const expiresAt = Date.parse(result.expiresAt);
      const age = Math.floor((expiresAt - Date.now()) / 1000);
      if (!Number.isFinite(age) || age <= 0 || age > 7200)
        throw new AuthFailure(401, "authentication_required");
      return respond({
        state: "onboarding",
        limited: true,
        pinConfigured: result.pinConfigured === true,
        unlocked: result.unlocked === true,
        expiresAt: result.expiresAt,
        ...(result.unlocked === true && typeof result.firstName === "string"
          ? { firstName: result.firstName.slice(0, 120) }
          : {}),
        ...(result.hasAccount === true ? { hasAccount: true } : {}),
      });
    }
    const command = async (action: string, payload: RecordValue): Promise<RecordValue> => {
      const response = await fetchImpl(`${supabaseUrl}/rest/v1/rpc/eva_patient_auth_command`, {
        method: "POST",
        headers: {
          ...serviceHeaders,
        },
        body: JSON.stringify({ p_action: action, p_payload: payload }),
        signal: AbortSignal.timeout(15_000),
      });
      if (!response.ok) throw new AuthFailure(503, "patient_auth_unavailable");
      const data = await response.json();
      if (!data || typeof data !== "object" || Array.isArray(data))
        throw new AuthFailure(503, "patient_auth_unavailable");
      return data;
    };
    const trust = cookie(request, TRUST);
    const deviceHash = trust ? hashBrowserToken(trust) : "";
    const proof = trust ? digest("proof", trust) : "";
    const pinHash = (pin: string) => digest("pin", `${deviceHash}:${pin}`);
    // Server-only Auth password of an account that has a PIN. It is derived on
    // demand, never stored or sent to the browser, and every PIN set/reset
    // moves to a new version, which ends the account's other native sessions.
    const nativeCredential = (userId: string, version: number) =>
      `Eva#1${digest("native-credential", `${userId}:${version}`)}`;
    const setNativeCredential = async (userId: string, version: number) => {
      const response = await fetchImpl(`${supabaseUrl}/auth/v1/admin/users/${userId}`, {
        method: "PUT",
        headers: serviceHeaders,
        body: JSON.stringify({ password: nativeCredential(userId, version) }),
        redirect: "error",
        signal: AbortSignal.timeout(15_000),
      });
      if (!response.ok) throw new AuthFailure(503, "patient_auth_unavailable");
    };
    const signInNative = async (phone: string, userId: string, version: number) => {
      const { data, error } = await auth.auth.signInWithPassword({
        phone,
        password: nativeCredential(userId, version),
      });
      if (error || !data.session?.expires_at || !data.user || data.user.id !== userId) {
        if (data?.session) await auth.auth.signOut({ scope: "local" }).catch(() => undefined);
        return null;
      }
      return {
        session: {
          access_token: data.session.access_token,
          refresh_token: data.session.refresh_token,
          expires_at: data.session.expires_at,
        } satisfies NativePatientSession,
        user: data.user,
      };
    };
    // Best effort: the login never waits for, or fails on, the WhatsApp notice.
    const sendNotice = (noticeId: unknown) => {
      if (!isUuid(noticeId)) return;
      void Promise.resolve()
        .then(() =>
          fetchImpl(`${supabaseUrl}/functions/v1/eva-patient-auth-notify`, {
            method: "POST",
            headers: serviceHeaders,
            body: JSON.stringify({ noticeId }),
            redirect: "error",
            signal: AbortSignal.timeout(15_000),
          }),
        )
        .catch(() => undefined);
    };
    // Asks Auth for the WhatsApp login code of a reserved challenge. Callers
    // never wait for it: an unknown CPF never pays that round trip, so waiting
    // would tell from the response time that the CPF exists.
    const sendReservedLoginCode = async (phone: string, challenge: string, browser: string) => {
      // Auth generates and verifies the OTP; its signed Send SMS hook routes
      // that same code through the dedicated existing WhatsApp device.
      let unconfirmed = false;
      try {
        const { error } = await auth.auth.signInWithOtp({
          phone,
          options: { shouldCreateUser: false, channel: "sms" },
        });
        unconfirmed = Boolean(error);
      } catch {
        unconfirmed = true;
      }
      if (unconfirmed) {
        console.warn("patient_auth_otp_request_unconfirmed");
        try {
          await command("request_fail", {
            token_hash: hashBrowserToken(challenge),
            browser_hash: hashBrowserToken(browser),
          });
        } catch {
          // Best-effort private receipt, no raw error or account disclosure.
        }
      }
    };
    // Codes this server issues itself (e-mail of an old account without phone,
    // and the phone being confirmed after that sign-in). The database keeps
    // only HMAC(pepper, challenge:code); the plain code goes once to the
    // service-only Edge that delivers it.
    const newOtpCode = () => randomInt(0, 1_000_000).toString().padStart(6, "0");
    const otpHmac = (purpose: string, tokenHash: string, code: string) =>
      digest(purpose, `${tokenHash}:${code}`);
    const sendCode = async (
      kind: "email" | "phone" | "phone_change",
      tokenHash: string,
      code: string | null,
      target?: "CODE_OLD" | "CODE_NEW" | "NOTICE_OLD" | "NOTICE_NEW",
    ) => {
      try {
        const response = await fetchImpl(`${supabaseUrl}/functions/v1/eva-patient-auth-send-code`, {
          method: "POST",
          headers: serviceHeaders,
          body: JSON.stringify({
            kind,
            tokenHash,
            ...(code ? { code } : {}),
            ...(target ? { target } : {}),
          }),
          redirect: "error",
          signal: AbortSignal.timeout(30_000),
        });
        if (!response.ok) console.warn("patient_auth_code_send_unconfirmed");
      } catch {
        console.warn("patient_auth_code_send_unconfirmed");
      }
    };
    // Every code request carries a fresh code HMAC: the database uses it only
    // when the CPF is an old account without phone (code by e-mail), so the
    // request and its answer look the same in every case.
    // typedPhone (sign-up only) never receives a code by itself: the database uses it only
    // to pick which number on record gets it (20261029460000).
    const reserveLoginCode = async (
      identifier: string,
      challenge: string,
      browser: string,
      typedPhone?: string,
    ) => {
      const tokenHash = hashBrowserToken(challenge),
        code = newOtpCode();
      const reserved = await command("request", {
        token_hash: tokenHash,
        identifier,
        identifier_hash: digest("identifier", identifier),
        browser_hash: hashBrowserToken(browser),
        ip_hash: digest("ip", clientIp ?? "unknown"),
        otp_hmac: otpHmac("email-otp", tokenHash, code),
        ...(typedPhone ? { typed_phone: typedPhone } : {}),
      });
      return { reserved, tokenHash, code };
    };
    // Sign-up of a CPF or phone that already has an account: the Edge says so
    // to this server only, and the database sends the login code to a WhatsApp
    // already on file (same rules and limits as "Entrar com código"). The send
    // is deferred; only when the typed number is not the one on record does the
    // answer carry the last two digits of the number that gets the code.
    const requestLoginCode = async (
      identifier: string,
      challenge: string,
      browser: string,
      typedPhone?: string,
    ): Promise<{ phoneTail?: string }> => {
      try {
        const { reserved, tokenHash, code } = await reserveLoginCode(
          identifier,
          challenge,
          browser,
          typedPhone,
        );
        if (typeof reserved.phone === "string")
          defer(sendReservedLoginCode(reserved.phone, challenge, browser));
        else if (reserved.channel === "email") defer(sendCode("email", tokenHash, code));
        return typeof reserved.phone === "string" &&
          reserved.typed_matches === false &&
          typeof reserved.phone_tail === "string" &&
          /^\d{2}$/.test(reserved.phone_tail)
          ? { phoneTail: reserved.phone_tail }
          : {};
      } catch {
        console.warn("patient_auth_otp_request_unconfirmed");
        return {};
      }
    };
    // A one-time sign-in token for the confirmed e-mail of an old account,
    // asked only after its e-mail code was verified. Auth sends nothing here.
    const emailSignInToken = async (email: string): Promise<string | null> => {
      try {
        const response = await fetchImpl(`${supabaseUrl}/auth/v1/admin/generate_link`, {
          method: "POST",
          headers: serviceHeaders,
          body: JSON.stringify({ type: "magiclink", email }),
          redirect: "error",
          signal: AbortSignal.timeout(15_000),
        });
        if (!response.ok) return null;
        const link = (await response.json()) as RecordValue & { properties?: RecordValue };
        const token = link.hashed_token ?? link.properties?.hashed_token;
        return typeof token === "string" && /^[A-Za-z0-9_-]{16,256}$/.test(token) ? token : null;
      } catch {
        return null;
      }
    };
    // C-Level alias (20261029460000): CPF + PIN on a new browser opens the native session
    // from the one-time token of the confirmed e-mail, never from the staff password.
    const signInByEmailLink = async (email: unknown, userId: string) => {
      if (typeof email !== "string" || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) return null;
      const token = await emailSignInToken(email);
      if (!token) return null;
      const { data, error } = await auth.auth.verifyOtp({ token_hash: token, type: "magiclink" });
      if (error || !data.session?.expires_at || !data.user || data.user.id !== userId) {
        if (data?.session) await auth.auth.signOut({ scope: "local" }).catch(() => undefined);
        return null;
      }
      return {
        session: {
          access_token: data.session.access_token,
          refresh_token: data.session.refresh_token,
          expires_at: data.session.expires_at,
        } satisfies NativePatientSession,
        user: data.user,
      };
    };
    // A login code typed on this browser: any of its recent challenge tokens
    // may be the one the code was sent for (WhatsApp, or e-mail for an old
    // account without phone, which then must confirm a phone first).
    const verifyLoginCode = async (code: string, cpf: string, browser: string) => {
      const challenges = challengeTokens(request);
      if (!challenges.length) throw new AuthFailure(401, "authentication_required");
      let payload = { token_hash: "", browser_hash: hashBrowserToken(browser) };
      let reserved: RecordValue = {};
      for (const challenge of challenges) {
        const tokenHash = hashBrowserToken(challenge);
        payload = { ...payload, token_hash: tokenHash };
        reserved = await command("verify_reserve", {
          ...payload,
          otp_hmac: otpHmac("email-otp", tokenHash, code),
        });
        if (
          (typeof reserved.phone === "string" || typeof reserved.email === "string") &&
          reserved.lease
        )
          break;
      }
      const viaEmail = reserved.channel === "email" && typeof reserved.email === "string";
      if ((!viaEmail && typeof reserved.phone !== "string") || !reserved.lease)
        throw new AuthFailure(401, "authentication_required");
      let signInToken: string | null = null;
      if (viaEmail) {
        signInToken = await emailSignInToken(reserved.email as string);
        if (!signInToken) {
          await command("verify_fail", { ...payload, lease: reserved.lease }).catch(
            () => undefined,
          );
          throw new AuthFailure(503, "patient_auth_unavailable");
        }
      }
      const { data, error } = signInToken
        ? await auth.auth.verifyOtp({ token_hash: signInToken, type: "magiclink" })
        : await auth.auth.verifyOtp({
            phone: reserved.phone as string,
            token: code,
            type: "sms",
          });
      if (error || !data.session?.expires_at || !data.user || data.user.id !== reserved.user_id) {
        // Never leave a native session alive for a user this challenge did not reserve.
        if (data?.session) await auth.auth.signOut({ scope: "local" }).catch(() => undefined);
        await command("verify_fail", { ...payload, lease: reserved.lease });
        throw new AuthFailure(401, "authentication_required");
      }
      const newTrust = newBrowserToken(),
        newHash = hashBrowserToken(newTrust);
      let completed: RecordValue;
      try {
        completed = await command("verify_complete", {
          ...payload,
          cpf_digits: cpf,
          // A verified WhatsApp code also lifts a paused PIN for this CPF.
          pin_identifier_hash: digest("identifier", cpf),
          lease: reserved.lease,
          user_id: data.user.id,
          native_session_id: nativeSessionId(data.session.access_token),
          device_hash: newHash,
          previous_device_hash: deviceHash,
          proof_hash: hashBrowserToken(digest("proof", newTrust)),
          ciphertext: sealNativeSession(
            {
              access_token: data.session.access_token,
              refresh_token: data.session.refresh_token,
              expires_at: data.session.expires_at,
            },
            encryptionKey,
            newHash,
          ),
        });
        if (completed.completed !== true) throw new AuthFailure(401, "authentication_required");
      } catch {
        await auth.auth.signOut({ scope: "local" }).catch(() => undefined);
        await command("verify_fail", { ...payload, lease: reserved.lease }).catch(() => undefined);
        throw new AuthFailure(401, "authentication_required");
      }
      cookies.push(setCookie(TRUST, newTrust, 30 * 86400), setCookie(CHALLENGE, "", 0));
      // An old account that came in by e-mail may only confirm its phone now.
      if (completed.phone_required === true)
        return { enabled: true, state: "phone_required", pinConfigured: false };
      return {
        enabled: true,
        state: "authenticated",
        user: publicUser(data.user),
        pinConfigured: completed.pin_configured === true,
        unlockedUntil: completed.unlocked_until,
      };
    };
    const companyCnpj = (value: unknown) => {
      if (typeof value !== "string") throw new AuthFailure(400, "invalid_request");
      try {
        return normalizePatientCompanyCnpj(value);
      } catch {
        throw new AuthFailure(400, "invalid_request");
      }
    };
    const companyDeclaration = (value: unknown) => {
      try {
        return normalizePatientCompanyDeclaration(value);
      } catch {
        throw new AuthFailure(400, "invalid_request");
      }
    };
    if (path === "/company/lookup") {
      if (Object.keys(body).length !== 1) throw new AuthFailure(400, "invalid_request");
      const cnpj = companyCnpj(body.cnpj);
      const ip = clientIp ?? "unknown";
      const budget = await fetchImpl(
        `${supabaseUrl}/rest/v1/rpc/eva_patient_company_lookup_budget`,
        {
          method: "POST",
          headers: serviceHeaders,
          body: JSON.stringify({ p_ip_hash: digest("company-lookup-ip", ip) }),
          redirect: "error",
          signal: AbortSignal.timeout(10_000),
        },
      );
      if (!budget.ok) throw new AuthFailure(503, "company_lookup_unavailable");
      if ((await budget.json())?.allowed !== true)
        throw new AuthFailure(429, "company_lookup_limited");
      try {
        const reference = await lookupPatientCompanyReference({
          cnpj,
          supabaseUrl,
          serviceHeaders,
          fetchImpl,
        });
        return respond({ reference });
      } catch {
        throw new AuthFailure(503, "company_lookup_unavailable");
      }
    }
    // Pré-cadastro do site (20261031150000): troca a passagem de uso único pelo nome e pelo
    // celular que a pessoa digitou no site, para o cadastro começar preenchido. Não confirma
    // nada: o celular segue confirmado só pelo código do WhatsApp do cadastro. Token errado,
    // vencido, usado ou limite de IP: a mesma resposta vazia. Nunca devolve o lead.
    if (path === "/registration/handoff") {
      if (
        Object.keys(body).length !== 1 ||
        typeof body.token !== "string" ||
        !/^[A-Za-z0-9_-]{43}$/.test(body.token)
      )
        return respond({});
      const upstream = await fetchImpl(`${supabaseUrl}/rest/v1/rpc/eva_portal_handoff_redeem`, {
        method: "POST",
        headers: serviceHeaders,
        body: JSON.stringify({
          p_token_sha256: hashBrowserToken(body.token),
          p_ip_hash: digest("portal-handoff-ip", clientIp ?? "unknown"),
        }),
        redirect: "error",
        signal: AbortSignal.timeout(10_000),
      });
      if (!upstream.ok) throw new AuthFailure(503, "patient_auth_unavailable");
      const redeemed: unknown = await upstream.json();
      const record =
        redeemed && typeof redeemed === "object" && !Array.isArray(redeemed)
          ? (redeemed as RecordValue)
          : {};
      const fullName =
        typeof record.fullName === "string" ? record.fullName.trim().replace(/\s+/g, " ") : "";
      const phone = patientWhatsAppPhone(typeof record.phone === "string" ? record.phone : "");
      if (fullName.length < 3 || fullName.length > 160 || !/\p{L}/u.test(fullName) || !phone.ok)
        return respond({});
      // The wizard keeps the national digits (DDD + 9 digits) and formats them on screen.
      return respond({ fullName, phone: phone.national });
    }
    if (path === "/registration/start" || path === "/registration/complete") {
      if ("password" in body) throw new AuthFailure(400, "invalid_request");
      const starting = path.endsWith("start");
      if (starting && ("companyCnpj" in body || "companyDetails" in body))
        throw new AuthFailure(400, "invalid_request");
      const requestedCompany =
        !starting && "companyCnpj" in body ? companyCnpj(body.companyCnpj) : null;
      if (!requestedCompany && "companyDetails" in body)
        throw new AuthFailure(400, "invalid_request");
      const declaredCompany =
        requestedCompany && "companyDetails" in body
          ? companyDeclaration(body.companyDetails)
          : null;
      // Format errors are not account data: answer them by name, so the form
      // can say which field to fix instead of waiting for a code that the Edge
      // would never send (it answers an invalid identity with a neutral 202).
      const fullName = typeof body.fullName === "string" ? body.fullName.trim() : "";
      if (fullName.length < 3 || fullName.length > 160 || !/\p{L}/u.test(fullName))
        throw new AuthFailure(400, "registration_name_invalid");
      if (typeof body.cpf !== "string" || !isValidCpf(body.cpf.replace(/\D/g, "")))
        throw new AuthFailure(400, "registration_cpf_invalid");
      const phone = patientWhatsAppPhone(typeof body.phone === "string" ? body.phone : "");
      if (!phone.ok)
        throw new AuthFailure(
          400,
          phone.reason === "landline"
            ? "registration_phone_landline"
            : "registration_phone_invalid",
        );
      const cpf = body.cpf.replace(/\D/g, "");
      // A reservation is bound to the exact name, CPF and phone it was made
      // for, and refuses other data in silence until it expires. Fixing a
      // typo (or a reload with other data) therefore starts a new one; the
      // same data again keeps it, so a lost answer can still be recovered.
      const identityTag = Buffer.from(
        digest(
          "registration-identity",
          `${fullName.replace(/\s+/g, " ")}|${cpf}|${phone.international}`,
        ),
        "hex",
      ).toString("base64url");
      const sameIdentity = cookie(request, REGISTRATION_IDENTITY) === identityTag;
      const previousRegistration =
        starting && body.resend !== true && !sameIdentity ? null : cookie(request, REGISTRATION);
      const registration = previousRegistration ?? (starting ? newBrowserToken() : null);
      const previousBrowser = cookie(request, BROWSER);
      const browser = previousBrowser ?? (starting ? newBrowserToken() : null);
      if (!registration || !browser || (body.resend === true && !previousRegistration))
        throw new AuthFailure(401, "authentication_required");
      const registrationTokenHash = hashBrowserToken(registration);
      const browserHash = hashBrowserToken(browser);
      const loginChallenge = newBrowserToken();
      // Retain the opaque recovery binding even if the Edge response is lost
      // after it has created the provisional reservation or Auth identity.
      if (starting) {
        // Every (re)send restarts the 10 minutes the new code is valid for.
        cookies.push(
          setCookie(REGISTRATION, registration, 600),
          setCookie(REGISTRATION_IDENTITY, identityTag, 600),
        );
        if (!previousBrowser) cookies.push(setCookie(BROWSER, browser, 30 * 86400));
        // Every sign-up request also prepends a login challenge token, used
        // only when the data already has an account (see requestLoginCode),
        // so the cookies never reveal which case it was.
        cookies.push(
          setCookie(
            CHALLENGE,
            [loginChallenge, ...challengeTokens(request)].slice(0, CHALLENGE_TOKENS).join("."),
            600,
          ),
        );
      }
      let native: { session: NativePatientSession; user: User } | null = null;
      let lease: unknown;
      let newTrust: string | null = null;
      let completionProof: RecordValue = {};
      let provisionalSession = false;
      let completionRequestSent = false;
      let explicitCompletionRejection = false;
      let registrationCompleted = false;
      try {
        if (!starting) {
          if (typeof body.otp !== "string" || !/^\d{6}$/.test(body.otp))
            throw new AuthFailure(400, "invalid_request");
          const reserved = await command("registration_verify_reserve", {
            token_hash: registrationTokenHash,
            browser_hash: browserHash,
          });
          lease = reserved.lease;
          if (typeof reserved.phone !== "string" || !lease) {
            // No sign-up reservation: the CPF or phone already had an account
            // and the code that arrived is a login code. It proves the
            // WhatsApp on file, so only now may the answer say so.
            if (!challengeTokens(request).length)
              throw new AuthFailure(401, "authentication_required");
            const signedIn = await verifyLoginCode(body.otp, cpf, browser);
            cookies.push(setCookie(REGISTRATION, "", 0), setCookie(REGISTRATION_IDENTITY, "", 0));
            return respond({ ...signedIn, completed: true, existingAccount: true });
          }
          const { data, error } = await auth.auth.verifyOtp({
            phone: reserved.phone,
            token: body.otp,
            type: "sms",
          });
          provisionalSession = !!data.session;
          if (error || !data.session?.expires_at || !data.user || data.user.id !== reserved.user_id)
            throw new AuthFailure(401, "authentication_required");
          native = {
            session: {
              access_token: data.session.access_token,
              refresh_token: data.session.refresh_token,
              expires_at: data.session.expires_at,
            },
            // verifyOtp already returned this user from the server-verified
            // session. A second /user request can fail transiently after OTP
            // succeeds and strand the short verification lease.
            user: data.user,
          };
          newTrust = newBrowserToken();
          const newHash = hashBrowserToken(newTrust);
          completionProof = {
            lease,
            userId: native.user.id,
            nativeSessionId: nativeSessionId(native.session.access_token),
            deviceHash: newHash,
            previousDeviceHash: deviceHash,
            proofHash: hashBrowserToken(digest("proof", newTrust)),
            ciphertext: sealNativeSession(native.session, encryptionKey, newHash),
          };
        }
        const {
          otp: ignoredOtp,
          companyCnpj: ignoredCompany,
          companyDetails: ignoredCompanyDetails,
          ...rest
        } = body;
        void ignoredOtp;
        void ignoredCompany;
        void ignoredCompanyDetails;
        // Start and completion send the same canonical number (55 + DDD + 9
        // digits), whatever the patient typed: with or without +55 or the 9.
        const identity = { ...rest, cpf, phone: phone.international };
        if (!starting) completionRequestSent = true;
        const upstream = await fetchImpl(
          `${supabaseUrl}/functions/v1/eva-patient-self-registration-${path.endsWith("start") ? "start" : "complete"}`,
          {
            method: "POST",
            headers: {
              ...serviceHeaders,
              origin: patientOrigin,
              "x-eva-patient-passwordless": "true",
              "x-eva-patient-native-registration": "true",
            },
            body: JSON.stringify({
              ...identity,
              registrationTokenHash,
              browserHash,
              ...(starting
                ? {
                    ipHash: digest("ip", clientIp ?? "unknown"),
                  }
                : {}),
              ...completionProof,
            }),
            signal: AbortSignal.timeout(30_000),
          },
        );
        if (!upstream.ok) {
          logRegistrationFailure(path, `edge_status_${upstream.status}`);
          throw new AuthFailure(503, "patient_auth_unavailable");
        }
        const result = await upstream.json();
        if (!starting && upstream.status === 202 && result?.accepted === true)
          explicitCompletionRejection = true;
        // Verified phone, but the CPF already has an EVA identity: nothing was
        // bound, so release the lease and tell the patient instead of retrying.
        if (!starting && result?.completed === false && result?.reason === "cpf_in_use") {
          explicitCompletionRejection = true;
          throw new AuthFailure(409, "registration_cpf_in_use");
        }
        if (starting) {
          const existing =
            result?.existingAccount === true
              ? await requestLoginCode(cpf, loginChallenge, browser, phone.international)
              : {};
          return respond(
            {
              accepted: true,
              ...(typeof result.challenge === "string" ? { challenge: result.challenge } : {}),
              // CPF already on record and the typed number is not its number: the code
              // went to the number on record, shown only by its last two digits.
              ...(existing.phoneTail
                ? { existingAccount: true, phoneTail: existing.phoneTail }
                : {}),
            },
            upstream.status,
          );
        }
        if (result.completed !== true || !native || !newTrust) {
          throw new AuthFailure(401, "authentication_required");
        }
        registrationCompleted = true;
        cookies.push(
          setCookie(TRUST, newTrust, 30 * 86400),
          setCookie(REGISTRATION, "", 0),
          setCookie(REGISTRATION_IDENTITY, "", 0),
        );
        let companyResult: RecordValue = {};
        if (requestedCompany) {
          try {
            const pending = await fetchImpl(
              `${supabaseUrl}/rest/v1/rpc/eva_patient_company_request`,
              {
                method: "POST",
                headers: {
                  apikey: publicKey,
                  authorization: `Bearer ${native.session.access_token}`,
                  "x-eva-patient-proof": digest("proof", newTrust),
                  "content-type": "application/json",
                },
                body: JSON.stringify({
                  p_action: "submit",
                  p_payload: {
                    cnpj: requestedCompany,
                    responsible_cpf: identity.cpf,
                    ...(declaredCompany ? { declared_company: declaredCompany } : {}),
                  },
                }),
                redirect: "error",
                signal: AbortSignal.timeout(15_000),
              },
            );
            if (!pending.ok) throw new Error("company_request_incomplete");
            const receipt = await pending.json();
            if (receipt?.request?.status !== "PENDING_DOCUMENTS")
              throw new Error("company_request_incomplete");
            companyResult = { companyRequest: receipt.request };
          } catch {
            // The verified PF account remains valid. A company transport failure
            // must not encourage another PF signup or claim corporate approval.
            companyResult = { companyRequestError: true };
          }
        }
        return respond({
          enabled: true,
          state: "authenticated",
          completed: true,
          user: publicUser(native.user),
          pinConfigured: false,
          unlockedUntil: result.unlocked_until,
          ...companyResult,
        });
      } catch (error) {
        // A failed enrollment must not leave its newly issued Auth refresh
        // session alive, even when the completion transport itself failed.
        if (provisionalSession) await auth.auth.signOut({ scope: "local" }).catch(() => undefined);
        // Release only when completion was not dispatched or Edge explicitly
        // returned its neutral rejection. A lost/non-success response is
        // ambiguous, so leave that lease to expire instead of reopening it.
        if (
          lease &&
          !registrationCompleted &&
          (!completionRequestSent || explicitCompletionRejection)
        ) {
          try {
            await command("registration_verify_fail", {
              token_hash: registrationTokenHash,
              browser_hash: browserHash,
              lease,
            });
          } catch {
            // Preserve the original failure; the lease still expires safely.
          }
        }
        throw error;
      }
    }
    const nativeHeaders = (session: NativePatientSession) => ({
      apikey: publicKey,
      authorization: `Bearer ${session.access_token}`,
      "x-eva-patient-proof": proof,
      "content-type": "application/json",
    });
    // Status do faturado (pós-pago) por CNPJ, decidido por um C-Level. Falha ou
    // RPC ausente não derruba a lista: o status fica null ("não consultado").
    const withBillingAuthorizations = async (
      requests: Array<Record<string, unknown>>,
      session: NativePatientSession,
    ) => {
      let byCnpj = new Map<string, Record<string, unknown>>();
      try {
        const upstream = await fetchImpl(
          `${supabaseUrl}/rest/v1/rpc/eva_patient_company_billing_authorizations`,
          {
            method: "POST",
            headers: nativeHeaders(session),
            body: "{}",
            redirect: "error",
            signal: AbortSignal.timeout(15_000),
          },
        );
        const receipt = upstream.ok ? await upstream.json() : null;
        if (Array.isArray(receipt?.authorizations)) {
          byCnpj = new Map(
            receipt.authorizations
              .filter((item: unknown) => item && typeof item === "object")
              .map((item: Record<string, unknown>) => [String(item.cnpj), item]),
          );
        }
      } catch {
        byCnpj = new Map();
      }
      return requests.map((item) => {
        const found = byCnpj.get(String(item.cnpj));
        return {
          ...item,
          billingAuthorization: found
            ? {
                status: found.status,
                maxLives: found.maxLives ?? null,
                dueBusinessDay: found.dueBusinessDay ?? null,
                validFrom: found.validFrom ?? null,
                validUntil: found.validUntil ?? null,
              }
            : null,
        };
      });
    };
    // Auth down, slow or rate limited is not "signed out": the browser keeps
    // its session and shows "sistema instável" instead of the login screen.
    const authFailure = (error: { status?: number } | null) =>
      error && (!error.status || error.status >= 500 || error.status === 429)
        ? new AuthFailure(503, "patient_auth_unavailable")
        : new AuthFailure(401, "authentication_required");
    const loadSession = async () => {
      if (!trust) throw new AuthFailure(401, "authentication_required");
      let stored = await command("session", { token_hash: deviceHash });
      if (stored.state !== "authenticated" || typeof stored.ciphertext !== "string")
        throw new AuthFailure(401, "authentication_required");
      let session = openNativeSession(stored.ciphertext, encryptionKey, deviceHash);
      if (session.expires_at <= Date.now() / 1000 + 60) {
        const lease = await command("refresh_reserve", { token_hash: deviceHash });
        if (!lease.lease || typeof lease.ciphertext !== "string") {
          // Another tab of this browser holds the 30 s refresh lease. Wait for
          // the session it stores instead of signing this tab out.
          let refreshed = false;
          for (let attempt = 0; attempt < 4 && !refreshed; attempt += 1) {
            await new Promise((resolve) => setTimeout(resolve, 750));
            stored = await command("session", { token_hash: deviceHash });
            if (stored.state !== "authenticated" || typeof stored.ciphertext !== "string")
              throw new AuthFailure(401, "authentication_required");
            session = openNativeSession(stored.ciphertext, encryptionKey, deviceHash);
            refreshed = session.expires_at > Date.now() / 1000 + 60;
          }
          if (!refreshed) throw new AuthFailure(503, "patient_auth_unavailable");
        } else {
          const current = openNativeSession(lease.ciphertext, encryptionKey, deviceHash);
          const { data, error } = await auth.auth.refreshSession({
            refresh_token: current.refresh_token,
          });
          if (error || !data.session?.expires_at) throw authFailure(error);
          session = {
            access_token: data.session.access_token,
            refresh_token: data.session.refresh_token,
            expires_at: data.session.expires_at,
          };
          const saved = await command("refresh_complete", {
            token_hash: deviceHash,
            lease: lease.lease,
            version: lease.version,
            ciphertext: sealNativeSession(session, encryptionKey, deviceHash),
            native_session_id: nativeSessionId(session.access_token),
          });
          if (saved.completed !== true) throw new AuthFailure(401, "authentication_required");
          stored = { ...stored, native_session_id: nativeSessionId(session.access_token) };
        }
      }
      const { data, error } = await auth.auth.getUser(session.access_token);
      if (error) throw authFailure(error);
      if (
        !data.user ||
        data.user.id !== stored.user_id ||
        nativeSessionId(session.access_token) !== stored.native_session_id
      )
        throw new AuthFailure(401, "authentication_required");
      const gate = await fetchImpl(`${supabaseUrl}/rest/v1/rpc/eva_patient_auth_session_gate`, {
        method: "POST",
        headers: nativeHeaders(session),
        body: "{}",
        signal: AbortSignal.timeout(15_000),
      });
      if (!gate.ok || (await gate.json()) !== true)
        throw new AuthFailure(401, "authentication_required");
      return { session, user: data.user, stored };
    };
    if (path === "/company/requests") {
      if (
        (body.action === "list" && Object.keys(body).length !== 1) ||
        (body.action === "submit" &&
          (Object.keys(body).some(
            (key) => !["action", "cnpj", "responsibleCpf", "companyDetails"].includes(key),
          ) ||
            typeof body.responsibleCpf !== "string" ||
            !isValidCpf(body.responsibleCpf))) ||
        (body.action !== "list" && body.action !== "submit")
      )
        throw new AuthFailure(400, "invalid_request");
      const cnpj = body.action === "submit" ? companyCnpj(body.cnpj) : null;
      const declaredCompany =
        body.action === "submit" && "companyDetails" in body
          ? companyDeclaration(body.companyDetails)
          : null;
      const current = await loadSession();
      if (current.stored.pin_configured !== true)
        throw new AuthFailure(401, "authentication_required");
      const upstream = await fetchImpl(`${supabaseUrl}/rest/v1/rpc/eva_patient_company_request`, {
        method: "POST",
        headers: nativeHeaders(current.session),
        body: JSON.stringify({
          p_action: body.action,
          p_payload:
            body.action === "submit"
              ? {
                  cnpj,
                  responsible_cpf: body.responsibleCpf,
                  ...(declaredCompany ? { declared_company: declaredCompany } : {}),
                }
              : {},
        }),
        redirect: "error",
        signal: AbortSignal.timeout(15_000),
      });
      if (!upstream.ok) throw new AuthFailure(400, "company_request_unavailable");
      const result = await upstream.json();
      if (body.action === "list" && Array.isArray(result?.requests)) {
        result.requests = await withBillingAuthorizations(result.requests, current.session);
      }
      await loadSession();
      return respond(result);
    }
    if (path === "/otp/request") {
      const identifier =
        typeof body.identifier === "string" ? body.identifier.replace(/\D/g, "") : "";
      if (!/^\d{10,15}$/.test(identifier)) throw new AuthFailure(400, "invalid_request");
      const browser = cookie(request, BROWSER) ?? newBrowserToken();
      const challenge = newBrowserToken();
      cookies.push(
        setCookie(BROWSER, browser, 30 * 86400),
        setCookie(
          CHALLENGE,
          [challenge, ...challengeTokens(request)].slice(0, CHALLENGE_TOKENS).join("."),
          600,
        ),
      );
      // Trust only an explicitly configured, overwritten ingress header; unknown
      // clients deliberately share a conservative database-backed IP budget.
      // The reservation is awaited (a database refusal is an error), the
      // Auth send is not (see requestLoginCode).
      const { reserved, tokenHash, code } = await reserveLoginCode(identifier, challenge, browser);
      if (typeof reserved.phone === "string") {
        const phone = reserved.phone;
        defer(sendReservedLoginCode(phone, challenge, browser));
      } else if (reserved.channel === "email") defer(sendCode("email", tokenHash, code));
      // Same answer for every case: it never says whether the CPF has an account.
      return respond(
        {
          ok: true,
          message:
            "Se houver uma conta com esse CPF, enviamos o código para o contato cadastrado: o WhatsApp (e também o e-mail cadastrado, se houver).",
        },
        202,
      );
    }
    if (path === "/otp/verify") {
      if (
        typeof body.code !== "string" ||
        !/^\d{6}$/.test(body.code) ||
        typeof body.cpf !== "string" ||
        !isValidCpf(body.cpf)
      )
        throw new AuthFailure(400, "invalid_request");
      const browser = cookie(request, BROWSER);
      if (!browser) throw new AuthFailure(401, "authentication_required");
      return respond(await verifyLoginCode(body.code, body.cpf, browser));
    }
    // An old account that came in by e-mail must confirm a phone before
    // anything else. The code goes by WhatsApp to the number typed here, and
    // the number is saved only after that code is verified. This device's
    // session opens nothing else until then (the session gate stays closed).
    if (path === "/phone/request") {
      if (!trust) throw new AuthFailure(401, "authentication_required");
      const phone = patientWhatsAppPhone(typeof body.phone === "string" ? body.phone : "");
      if (!phone.ok)
        throw new AuthFailure(
          400,
          phone.reason === "landline" ? "phone_landline" : "phone_invalid",
        );
      const enroll = newBrowserToken(),
        enrollHash = hashBrowserToken(enroll),
        code = newOtpCode();
      const reserved = await command("phone_enroll_request", {
        device_hash: deviceHash,
        token_hash: enrollHash,
        phone: phone.international,
        otp_hmac: otpHmac("phone-enroll-otp", enrollHash, code),
        ip_hash: digest("ip", clientIp ?? "unknown"),
      });
      if (reserved.state === "rate_limited") throw new AuthFailure(429, "phone_rate_limited");
      if (reserved.state === "phone_in_use") throw new AuthFailure(409, "phone_in_use");
      if (reserved.state !== "requested") throw new AuthFailure(401, "authentication_required");
      cookies.push(setCookie(PHONE_ENROLL, enroll, 600));
      defer(sendCode("phone", enrollHash, code));
      return respond({ ok: true }, 202);
    }
    if (path === "/phone/verify") {
      if (typeof body.code !== "string" || !/^\d{6}$/.test(body.code))
        throw new AuthFailure(400, "invalid_request");
      const enroll = cookie(request, PHONE_ENROLL);
      if (!trust || !enroll) throw new AuthFailure(401, "authentication_required");
      const enrollHash = hashBrowserToken(enroll);
      const verified = await command("phone_enroll_verify", {
        device_hash: deviceHash,
        token_hash: enrollHash,
        otp_hmac: otpHmac("phone-enroll-otp", enrollHash, body.code),
      });
      if (
        !isUuid(verified.user_id) ||
        !isUuid(verified.lease) ||
        typeof verified.phone !== "string" ||
        !/^\+55\d{11}$/.test(verified.phone)
      )
        throw new AuthFailure(401, "authentication_required");
      const saved = await fetchImpl(`${supabaseUrl}/auth/v1/admin/users/${verified.user_id}`, {
        method: "PUT",
        headers: serviceHeaders,
        body: JSON.stringify({ phone: verified.phone, phone_confirm: true }),
        redirect: "error",
        signal: AbortSignal.timeout(15_000),
      });
      // Auth refuses a number that another account already uses.
      if (!saved.ok)
        throw saved.status === 422
          ? new AuthFailure(409, "phone_in_use")
          : new AuthFailure(503, "patient_auth_unavailable");
      const completed = await command("phone_enroll_complete", {
        device_hash: deviceHash,
        token_hash: enrollHash,
        lease: verified.lease,
      });
      if (completed.completed !== true) throw new AuthFailure(503, "patient_auth_unavailable");
      cookies.push(setCookie(PHONE_ENROLL, "", 0));
      const current = await loadSession();
      return respond({
        enabled: true,
        state: "authenticated",
        user: publicUser(current.user),
        pinConfigured: completed.pin_configured === true,
        unlockedUntil: current.stored.unlocked_until,
      });
    }
    // Troca de número (flag eva.troca_numero_otp_duplo, 20261031232930): sessão aberta e
    // destravada pelo PIN neste aparelho; um código vai ao número seguro atual e outro ao
    // novo, e os dois são digitados aqui. O banco decide tudo e grava canal, quem e quando.
    if (path === "/phone-change/status") {
      if (!trust) return respond({ enabled: false });
      const status = await command("phone_change_status", { device_hash: deviceHash });
      return respond({
        enabled: status.enabled === true,
        ...(status.enabled === true && typeof status.phoneHint === "string"
          ? { phoneHint: status.phoneHint.slice(-4) }
          : {}),
      });
    }
    if (path === "/phone-change/request") {
      if (!trust) throw new AuthFailure(401, "authentication_required");
      const phone = patientWhatsAppPhone(typeof body.phone === "string" ? body.phone : "");
      if (!phone.ok)
        throw new AuthFailure(
          400,
          phone.reason === "landline" ? "phone_landline" : "phone_invalid",
        );
      const change = newBrowserToken(),
        changeHash = hashBrowserToken(change),
        codeOld = newOtpCode(),
        codeNew = newOtpCode();
      const reserved = await command("phone_change_request", {
        device_hash: deviceHash,
        token_hash: changeHash,
        new_phone: phone.international,
        otp_hmac_old: otpHmac("phone-change-old-otp", changeHash, codeOld),
        otp_hmac_new: otpHmac("phone-change-new-otp", changeHash, codeNew),
        ip_hash: digest("ip", clientIp ?? "unknown"),
      });
      const state = typeof reserved.state === "string" ? reserved.state : "";
      if (state === "rate_limited") throw new AuthFailure(429, "phone_rate_limited");
      // Número de outra conta e número inválido dão a mesma resposta neutra: o portal não
      // pode servir para descobrir quais números têm conta (recheck da revisão, 29/10).
      if (state === "phone_in_use" || state === "phone_invalid")
        throw new AuthFailure(400, "phone_unavailable");
      if (state === "same_phone") throw new AuthFailure(409, "phone_same");
      if (state === "pin_recent") throw new AuthFailure(403, "phone_change_pin_recent");
      if (state === "disabled" || state === "no_safe_phone")
        throw new AuthFailure(403, "phone_change_unavailable");
      if (state !== "requested") throw new AuthFailure(401, "authentication_required");
      cookies.push(setCookie(PHONE_CHANGE, change, 600));
      defer(sendCode("phone_change", changeHash, codeOld, "CODE_OLD"));
      defer(sendCode("phone_change", changeHash, codeNew, "CODE_NEW"));
      return respond(
        {
          ok: true,
          oldHint: typeof reserved.oldHint === "string" ? reserved.oldHint.slice(-4) : "",
          newHint: typeof reserved.newHint === "string" ? reserved.newHint.slice(-4) : "",
        },
        202,
      );
    }
    if (path === "/phone-change/verify") {
      if (
        typeof body.codeOld !== "string" ||
        !/^\d{6}$/.test(body.codeOld) ||
        typeof body.codeNew !== "string" ||
        !/^\d{6}$/.test(body.codeNew)
      )
        throw new AuthFailure(400, "invalid_request");
      const change = cookie(request, PHONE_CHANGE);
      if (!trust || !change) throw new AuthFailure(401, "authentication_required");
      const changeHash = hashBrowserToken(change);
      const verified = await command("phone_change_verify", {
        device_hash: deviceHash,
        token_hash: changeHash,
        otp_hmac_old: otpHmac("phone-change-old-otp", changeHash, body.codeOld),
        otp_hmac_new: otpHmac("phone-change-new-otp", changeHash, body.codeNew),
      });
      const state = typeof verified.state === "string" ? verified.state : "";
      if (state === "wrong_code") throw new AuthFailure(400, "phone_change_code_invalid");
      if (state === "phone_in_use") throw new AuthFailure(400, "phone_unavailable");
      if (state === "locked" || state === "expired") {
        cookies.push(setCookie(PHONE_CHANGE, "", 0));
        throw new AuthFailure(410, "phone_change_expired");
      }
      if (state !== "completed") throw new AuthFailure(401, "authentication_required");
      cookies.push(setCookie(PHONE_CHANGE, "", 0));
      // Aviso aos dois números (sem código, sem link).
      defer(sendCode("phone_change", changeHash, null, "NOTICE_OLD"));
      defer(sendCode("phone_change", changeHash, null, "NOTICE_NEW"));
      return respond({
        ok: true,
        phoneHint: typeof verified.newHint === "string" ? verified.newHint.slice(-4) : "",
      });
    }
    if (path === "/session") {
      if (!trust) return respond({ enabled: true, state: "anonymous" });
      const stored = await command("session", { token_hash: deviceHash });
      if (!stored.state) {
        cookies.push(setCookie(TRUST, "", 0));
        return respond({ enabled: true, state: "anonymous" });
      }
      if (stored.state === "phone_required")
        return respond({ enabled: true, state: "phone_required", pinConfigured: false });
      if (stored.state === "locked")
        return respond({
          enabled: true,
          state: "locked",
          pinConfigured: stored.pin_configured === true,
        });
      const current = await loadSession();
      return respond({
        enabled: true,
        state: "authenticated",
        user: publicUser(current.user),
        pinConfigured: current.stored.pin_configured === true,
        unlockedUntil: current.stored.unlocked_until,
      });
    }
    if (["/lock", "/logout"].includes(path)) {
      const result = trust ? await command(path.slice(1), { token_hash: deviceHash }) : {};
      if (path === "/logout") {
        cookies.push(setCookie(TRUST, "", 0), setCookie(CHALLENGE, "", 0));
        if (typeof result.ciphertext === "string") {
          const session = openNativeSession(result.ciphertext, encryptionKey, deviceHash);
          await fetchImpl(`${supabaseUrl}/auth/v1/logout?scope=local`, {
            method: "POST",
            headers: nativeHeaders(session),
            signal: AbortSignal.timeout(10_000),
          }).catch(() => undefined);
        }
      }
      return respond({ ok: true });
    }
    // CPF + account PIN works from any browser. "/unlock" is the previous
    // build's name for the same request and keeps working during a rollout.
    if (path === "/pin/login" || path === "/unlock") {
      if (
        !isPatientPin(body.pin) ||
        typeof body.cpf !== "string" ||
        !/^\d{11}$/.test(body.cpf) ||
        !isValidCpf(body.cpf)
      )
        throw new AuthFailure(400, "invalid_request");
      const browser = cookie(request, BROWSER) ?? newBrowserToken();
      cookies.push(setCookie(BROWSER, browser, 30 * 86400));
      const browserHash = hashBrowserToken(browser);
      const reserved = await command("pin_login", {
        identifier: body.cpf,
        identifier_hash: digest("identifier", body.cpf),
        ip_hash: digest("ip", clientIp ?? "unknown"),
        ip_known: Boolean(clientIp),
        browser_hash: browserHash,
        pin_secret: digest("account-pin", body.pin),
        upgrade_allowed: !isTrivialPatientPin(body.pin),
        ...(trust ? { token_hash: deviceHash, legacy_pin_hash: pinHash(body.pin) } : {}),
      });
      if (reserved.state === "locked") throw new AuthFailure(429, "pin_locked");
      if (reserved.state === "rate_limited") throw new AuthFailure(429, "pin_rate_limited");
      if (reserved.mode === "unlocked" && reserved.completed === true) {
        const current = await loadSession();
        return respond({
          enabled: true,
          state: "authenticated",
          user: publicUser(current.user),
          pinConfigured: true,
          unlockedUntil: current.stored.unlocked_until,
        });
      }
      // Wrong PIN, unknown CPF and ineligible account share this one answer.
      if (
        reserved.mode !== "session" ||
        !isUuid(reserved.user_id) ||
        !isUuid(reserved.login_id) ||
        !isUuid(reserved.lease) ||
        typeof reserved.phone !== "string" ||
        !/^\+\d{10,15}$/.test(reserved.phone)
      )
        throw new AuthFailure(401, "pin_invalid");
      const login = {
        login_id: reserved.login_id,
        lease: reserved.lease,
        browser_hash: browserHash,
      };
      // A C-Level alias (20261029460000) is the staff user itself: its Auth password is the
      // staff login and is never set here. The session comes from a one-time sign-in token
      // of the confirmed e-mail (Auth sends nothing), like the e-mail code of old accounts.
      const emailLink = reserved.credential_mode === "email_link";
      const version = emailLink ? 0 : Math.max(Number(reserved.credential_version) || 0, 1);
      let native: Awaited<ReturnType<typeof signInNative>> = null;
      try {
        if (emailLink) {
          native = await signInByEmailLink(reserved.email, reserved.user_id);
        } else {
          // An account upgraded from a device PIN gets its credential on first use.
          if (Number(reserved.credential_version) === 0)
            await setNativeCredential(reserved.user_id, version);
          native = await signInNative(reserved.phone, reserved.user_id, version);
        }
      } catch {
        native = null;
      }
      if (!native) {
        await command("pin_login_abort", login).catch(() => undefined);
        throw new AuthFailure(503, "patient_auth_unavailable");
      }
      const newTrust = newBrowserToken(),
        newHash = hashBrowserToken(newTrust);
      let completed: RecordValue = {};
      try {
        completed = await command("pin_login_complete", {
          ...login,
          credential_version: version,
          native_session_id: nativeSessionId(native.session.access_token),
          device_hash: newHash,
          previous_device_hash: deviceHash,
          proof_hash: hashBrowserToken(digest("proof", newTrust)),
          ciphertext: sealNativeSession(native.session, encryptionKey, newHash),
        });
      } catch {
        completed = {};
      }
      if (completed.completed !== true) {
        await auth.auth.signOut({ scope: "local" }).catch(() => undefined);
        throw new AuthFailure(503, "patient_auth_unavailable");
      }
      cookies.push(setCookie(TRUST, newTrust, 30 * 86400), setCookie(CHALLENGE, "", 0));
      sendNotice(completed.notice_id);
      return respond({
        enabled: true,
        state: "authenticated",
        user: publicUser(native.user),
        pinConfigured: true,
        unlockedUntil: completed.unlocked_until,
      });
    }
    // Creating or replacing the account PIN needs a WhatsApp code verified on
    // this browser in the last 10 minutes (checked by the database).
    if (path === "/pin") {
      if (!isPatientPin(body.pin) || ("confirmation" in body && body.confirmation !== body.pin))
        throw new AuthFailure(400, "invalid_request");
      if (isTrivialPatientPin(body.pin)) throw new AuthFailure(400, "pin_too_simple");
      if (!trust) throw new AuthFailure(401, "authentication_required");
      const previous = await loadSession();
      const prepared = await command("account_pin_prepare", { token_hash: deviceHash });
      const version = Number(prepared.credential_version);
      if (
        !isUuid(prepared.lease) ||
        !isUuid(prepared.user_id) ||
        typeof prepared.phone !== "string" ||
        !/^\+\d{10,15}$/.test(prepared.phone) ||
        !Number.isInteger(version) ||
        version < 1
      )
        throw new AuthFailure(401, "authentication_required");
      // C-Level alias (20261029460000): the Auth password is the staff login, so it is never
      // rotated. The PIN is saved on this device's current native session; the database
      // ends the other portal devices only.
      if (prepared.credential_mode === "current_session") {
        let saved: RecordValue = {};
        try {
          saved = await command("account_pin_set", {
            token_hash: deviceHash,
            lease: prepared.lease,
            pin_secret: digest("account-pin", body.pin),
            native_session_id: previous.stored.native_session_id,
            ciphertext: sealNativeSession(previous.session, encryptionKey, deviceHash),
          });
        } catch {
          saved = {};
        }
        if (saved.completed !== true) throw new AuthFailure(401, "authentication_required");
        sendNotice(saved.notice_id);
        const current = await loadSession();
        return respond({
          enabled: true,
          state: "authenticated",
          user: publicUser(current.user),
          pinConfigured: true,
          unlockedUntil: current.stored.unlocked_until,
        });
      }
      // Rotating the credential ends every other native session of the account.
      await setNativeCredential(prepared.user_id, version);
      // The database still stores version - 1 until account_pin_set succeeds.
      // If anything below fails, put the Auth password back to that version,
      // or every later CPF + PIN login would fail with "sistema instável".
      const userId = prepared.user_id;
      const restoreCredential = () =>
        version > 1
          ? setNativeCredential(userId, version - 1).catch(() => undefined)
          : Promise.resolve();
      const native = await signInNative(prepared.phone, prepared.user_id, version).catch(
        () => null,
      );
      if (!native) {
        await restoreCredential();
        throw new AuthFailure(503, "patient_auth_unavailable");
      }
      let saved: RecordValue = {};
      try {
        saved = await command("account_pin_set", {
          token_hash: deviceHash,
          lease: prepared.lease,
          pin_secret: digest("account-pin", body.pin),
          credential_version: version,
          native_session_id: nativeSessionId(native.session.access_token),
          ciphertext: sealNativeSession(native.session, encryptionKey, deviceHash),
        });
      } catch (error) {
        // A lost answer (timeout, dropped connection) may hide a saved PIN, so
        // the credential stays; a database refusal (AuthFailure) restores it.
        saved = error instanceof AuthFailure ? {} : { ambiguous: true };
      }
      if (saved.completed !== true) {
        await auth.auth.signOut({ scope: "local" }).catch(() => undefined);
        if (saved.ambiguous !== true) await restoreCredential();
        throw new AuthFailure(401, "authentication_required");
      }
      await fetchImpl(`${supabaseUrl}/auth/v1/logout?scope=local`, {
        method: "POST",
        headers: nativeHeaders(previous.session),
        signal: AbortSignal.timeout(10_000),
      }).catch(() => undefined);
      sendNotice(saved.notice_id);
      const current = await loadSession();
      return respond({
        enabled: true,
        state: "authenticated",
        user: publicUser(current.user),
        pinConfigured: true,
        unlockedUntil: current.stored.unlocked_until,
      });
    }
    if (path === "/privacy/accept") {
      // Only the exact text this build shows can be accepted. The user agent
      // and the IP come from this request, never from the browser payload, and
      // the IP is kept only as a keyed digest (and only behind a trusted ingress header).
      if (
        body.versionId !== PATIENT_PRIVACY_POLICY.versionId ||
        body.contentSha256 !== PATIENT_PRIVACY_POLICY.contentSha256 ||
        body.accepted !== true
      )
        throw new AuthFailure(409, "policy_version_changed");
      const { session } = await loadSession();
      const ip = clientIp;
      const upstream = await fetchImpl(
        `${supabaseUrl}/rest/v1/rpc/eva_patient_privacy_policy_accept`,
        {
          method: "POST",
          headers: nativeHeaders(session),
          body: JSON.stringify({
            p_version_id: PATIENT_PRIVACY_POLICY.versionId,
            p_content_sha256: PATIENT_PRIVACY_POLICY.contentSha256,
            p_user_agent: (request.headers.get("user-agent") ?? "").slice(0, 512) || null,
            p_ip_hash: ip ? digest("privacy-ip", ip) : null,
          }),
          signal: AbortSignal.timeout(15_000),
        },
      );
      // A refused acceptance is not a dead session: only a real 401 is.
      if (!upstream.ok)
        throw upstream.status === 401
          ? new AuthFailure(401, "authentication_required")
          : upstream.status === 400
            ? new AuthFailure(409, "policy_version_changed")
            : upstream.status === 403
              ? new AuthFailure(403, "operation_denied")
              : new AuthFailure(400, "patient_operation_failed");
      const data = (await upstream.json()) as RecordValue;
      if (data?.accepted !== true) throw new AuthFailure(403, "operation_denied");
      return respond({
        accepted: true,
        versionId: data.versionId,
        contentSha256: data.contentSha256,
        acceptedAt: data.acceptedAt,
      });
    }
    if (path === "/proposal/accept") {
      // Aceite da proposta pelo link /proposta/:token (F50-P, flag eva.proposta_profissional).
      // Quem aceita já confirmou a identidade no login do portal (CPF + código no WhatsApp ou
      // PIN). O banco recalcula o conteúdo, confere o hash que a pessoa viu e grava a prova; o
      // user-agent e o digest do IP vêm desta requisição, nunca do navegador.
      if (
        typeof body.token !== "string" ||
        !/^[A-Za-z0-9_-]{43}$/.test(body.token) ||
        typeof body.contentSha256 !== "string" ||
        !/^[0-9a-f]{64}$/.test(body.contentSha256) ||
        body.accepted !== true
      )
        throw new AuthFailure(400, "patient_operation_failed");
      if (body.termsVersionId !== PATIENT_TERMS_OF_USE.versionId)
        throw new AuthFailure(409, "terms_version_changed");
      const { session } = await loadSession();
      const ip = clientIp;
      const upstream = await fetchImpl(
        `${supabaseUrl}/rest/v1/rpc/eva_patient_proposal_link_accept`,
        {
          method: "POST",
          headers: nativeHeaders(session),
          body: JSON.stringify({
            p_token: body.token,
            p_content_sha256: body.contentSha256,
            p_terms_version_id: PATIENT_TERMS_OF_USE.versionId,
            p_user_agent: (request.headers.get("user-agent") ?? "").slice(0, 512) || null,
            p_ip_hash: ip ? digest("proposal-ip", ip) : null,
          }),
          signal: AbortSignal.timeout(20_000),
        },
      );
      if (!upstream.ok) {
        if (upstream.status === 401) throw new AuthFailure(401, "authentication_required");
        const code = await patientBusinessErrorCode(upstream);
        throw new AuthFailure(upstream.status === 403 ? 403 : 409, code);
      }
      const data = (await upstream.json()) as RecordValue;
      if (typeof data?.proposalId !== "string") throw new AuthFailure(403, "operation_denied");
      return respond({
        accepted: true,
        proposalId: data.proposalId,
        contractId: data.contractId ?? null,
        installmentId: data.installmentId ?? null,
        next: data.next,
        acceptedAt: data.acceptedAt ?? null,
        replayed: data.replayed === true,
      });
    }
    if (path === "/terms/accept" || path === "/plan/cancel" || path === "/billing/accept") {
      // Contract consent records (Terms of Use, cancellation with the fine the
      // patient saw, post-paid billing acceptance). Same rules as the privacy
      // acceptance: user agent and IP come from this request, never from the
      // payload, and the IP is kept only as a keyed digest.
      const changed = path === "/plan/cancel" ? "quote_changed" : "terms_version_changed";
      let rpc: string;
      let args: RecordValue;
      if (path === "/terms/accept") {
        if (
          body.versionId !== PATIENT_TERMS_OF_USE.versionId ||
          body.contentSha256 !== PATIENT_TERMS_OF_USE.contentSha256 ||
          body.accepted !== true
        )
          throw new AuthFailure(409, changed);
        rpc = "eva_patient_terms_accept";
        args = {
          p_version_id: PATIENT_TERMS_OF_USE.versionId,
          p_content_sha256: PATIENT_TERMS_OF_USE.contentSha256,
        };
      } else if (path === "/plan/cancel") {
        if (
          !isUuid(body.contractId) ||
          typeof body.quoteSha256 !== "string" ||
          !/^[0-9a-f]{64}$/.test(body.quoteSha256) ||
          body.confirmed !== true
        )
          throw new AuthFailure(400, "patient_operation_failed");
        rpc = "eva_patient_plan_cancel";
        args = { p_contract_id: body.contractId, p_quote_sha256: body.quoteSha256 };
      } else {
        if (!isUuid(body.contractId) || body.accepted !== true)
          throw new AuthFailure(400, "patient_operation_failed");
        if (body.termsVersionId !== PATIENT_TERMS_OF_USE.versionId)
          throw new AuthFailure(409, changed);
        rpc = "eva_patient_postpaid_billing_accept";
        args = {
          p_contract_id: body.contractId,
          p_terms_version_id: PATIENT_TERMS_OF_USE.versionId,
        };
      }
      const { session } = await loadSession();
      const ip = clientIp;
      const upstream = await fetchImpl(`${supabaseUrl}/rest/v1/rpc/${rpc}`, {
        method: "POST",
        headers: nativeHeaders(session),
        body: JSON.stringify({
          ...args,
          p_user_agent: (request.headers.get("user-agent") ?? "").slice(0, 512) || null,
          p_ip_hash: ip ? digest("contract-ip", ip) : null,
        }),
        signal: AbortSignal.timeout(15_000),
      });
      // A refused consent is not a dead session: only a real 401 is. Only the
      // database's own "version/quote changed" answer asks the patient to look
      // again; any other refusal keeps its business code, so a persistent
      // error is never shown as "os valores mudaram" in a loop.
      if (!upstream.ok) {
        if (upstream.status === 401) throw new AuthFailure(401, "authentication_required");
        const code = await patientBusinessErrorCode(upstream);
        if (
          code ===
          (path === "/plan/cancel"
            ? "patient_plan_cancel_quote_changed"
            : "patient_terms_version_mismatch")
        )
          throw new AuthFailure(409, changed);
        throw upstream.status === 403
          ? new AuthFailure(403, code === "patient_operation_failed" ? "operation_denied" : code)
          : new AuthFailure(400, code);
      }
      const data = (await upstream.json()) as RecordValue;
      if (path === "/terms/accept") {
        if (data?.accepted !== true) throw new AuthFailure(403, "operation_denied");
        return respond({
          accepted: true,
          versionId: data.versionId,
          contentSha256: data.contentSha256,
          acceptedAt: data.acceptedAt,
        });
      }
      if (path === "/plan/cancel") {
        if (data?.status !== "CANCELLED") throw new AuthFailure(403, "operation_denied");
        return respond({
          status: "CANCELLED",
          contractId: data.contractId,
          cancelledAt: data.cancelledAt,
          fineCents: data.fineCents,
          remainingMonths: data.remainingMonths,
          fineReason: data.fineReason,
          accessUntil: data.accessUntil,
          fineInstallmentId: data.fineInstallmentId,
          providerCancellationPending: data.providerCancellationPending,
          replayed: data.replayed,
        });
      }
      if (data?.accepted !== true) throw new AuthFailure(403, "operation_denied");
      return respond({
        accepted: true,
        acceptedAt: data.acceptedAt,
        contractId: data.contractId,
        firstInvoice: data.firstInvoice,
        contractActivated: data.contractActivated,
        contractStatus: data.contractStatus,
        fidelityStartsOn: data.fidelityStartsOn,
        fidelityEndsOn: data.fidelityEndsOn,
      });
    }
    if (path === "/account/delete-request") {
      // Own route, not /proxy: it needs the confirmation, and a completed deletion ends this very
      // session, so the check /proxy does after the call would turn the answer into a 401.
      if (body.confirmed !== true) throw new AuthFailure(400, "patient_operation_failed");
      const reason =
        typeof body.reason === "string" ? body.reason.trim().slice(0, 500) || null : null;
      const { session } = await loadSession();
      const upstream = await fetchImpl(
        `${supabaseUrl}/rest/v1/rpc/eva_patient_account_delete_request`,
        {
          method: "POST",
          headers: nativeHeaders(session),
          body: JSON.stringify({ p_reason: reason }),
          signal: AbortSignal.timeout(30_000),
        },
      );
      if (!upstream.ok) {
        if (upstream.status === 401) throw new AuthFailure(401, "authentication_required");
        const code = await patientBusinessErrorCode(upstream);
        throw upstream.status === 403
          ? new AuthFailure(403, code === "patient_operation_failed" ? "operation_denied" : code)
          : new AuthFailure(400, code);
      }
      const data = (await upstream.json()) as RecordValue;
      const resolution = data?.resolution as RecordValue | undefined;
      if (resolution?.state === "COMPLETED")
        cookies.push(setCookie(TRUST, "", 0), setCookie(CHALLENGE, "", 0));
      else await loadSession();
      return respond({ data });
    }
    if (path === "/proxy") {
      const kind = body.kind,
        name = body.name;
      if (
        typeof name !== "string" ||
        !(
          (kind === "rpc" && (RPC.has(name) || options.additionalRpc?.has(name) === true)) ||
          (kind === "function" && FUNCTIONS.has(name))
        )
      )
        throw new AuthFailure(403, "operation_denied");
      if (kind === "function" && name === "eva-clinic-appointment") {
        const args = body.args as RecordValue | undefined;
        // Only the existing patient appointment actions. Ownership stays in
        // eva_clinic_authorized_request under the native JWT/proof below.
        if (
          !args ||
          typeof args !== "object" ||
          Array.isArray(args) ||
          Object.keys(args).length !== 2 ||
          typeof args.request_id !== "string" ||
          !/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(args.request_id) ||
          (args.action !== "recheck" && args.action !== "commit")
        )
          throw new AuthFailure(403, "operation_denied");
      }
      const { session } = await loadSession();
      const upstream = await fetchImpl(
        `${supabaseUrl}/${kind === "rpc" ? "rest/v1/rpc" : "functions/v1"}/${name}`,
        {
          method: "POST",
          headers: nativeHeaders(session),
          body: JSON.stringify(body.args ?? {}),
          signal: AbortSignal.timeout(30_000),
        },
      );
      // Only a real upstream 401 means the session is gone. A 403 is one
      // operation being refused (e.g. a separate-principal account asking to
      // claim a dependent slot); it must not lock the whole patient session.
      // PostgREST answers 403 for errcode 42501, which is also how most
      // business refusals are raised ("patient_postpaid_lives_full",
      // "sales_proposal_lead_mismatch"), so their code crosses as well.
      if (!upstream.ok) {
        if (upstream.status === 401) return respond({ error: "patient_operation_failed" }, 401);
        const code = await patientBusinessErrorCode(upstream);
        return upstream.status === 403
          ? respond({ error: code === "patient_operation_failed" ? "operation_denied" : code }, 403)
          : respond({ error: code }, 400);
      }
      const data = await upstream.json();
      // Do not return an in-flight response after another tab locks this device.
      await loadSession();
      return respond({ data });
    }
    if (path === "/profile") {
      const { session, user } = await loadSession();
      if (body.action === "read")
        return respond({
          fullName: String(user.user_metadata?.full_name ?? ""),
          email: String(user.user_metadata?.patient_contact_email ?? ""),
        });
      const fullName =
        typeof body.fullName === "string"
          ? body.fullName.trim()
          : String(user.user_metadata?.full_name ?? "");
      const email = typeof body.email === "string" ? body.email.trim() : "";
      if (
        fullName.length < 3 ||
        fullName.length > 160 ||
        email.length > 254 ||
        (email && !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email))
      )
        throw new AuthFailure(400, "invalid_request");
      const updated = await fetchImpl(`${supabaseUrl}/auth/v1/user`, {
        method: "PUT",
        headers: nativeHeaders(session),
        body: JSON.stringify({
          data: { full_name: fullName, patient_contact_email: email || null },
        }),
        signal: AbortSignal.timeout(15_000),
      });
      if (!updated.ok) throw new AuthFailure(400, "patient_operation_failed");
      await loadSession();
      return respond({ ok: true });
    }
    return respond({ error: "not_found" }, 404);
  } catch (error) {
    if (path.startsWith("/registration/"))
      logRegistrationFailure(path, error instanceof AuthFailure ? error.code : "exception");
    if (error instanceof AuthFailure) return respond({ error: error.code }, error.status);
    return respond({ error: "patient_auth_unavailable" }, 503);
  }
}
