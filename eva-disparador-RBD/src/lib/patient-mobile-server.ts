import {
  normalizePatientCompanyCnpj,
  normalizePatientCompanyDeclaration,
} from "./patient-company-reference";
import { createPatientAuthResponse, trustedPatientClientIp } from "./patient-auth-server";
import {
  hashBrowserToken,
  isPatientPin,
  newBrowserToken,
  openPatientValue,
  patientAuthDigest,
  sealPatientValue,
} from "./patient-auth-crypto";
import { isValidCpf } from "./patient-plan-selection";
import { isTrivialPatientPin } from "./patient-pin-policy";
import { patientWhatsAppPhone } from "./patient-phone-format";
import { PATIENT_PRIVACY_POLICY } from "./patient-privacy-policy";
import { PATIENT_TERMS_OF_USE } from "./patient-terms-of-use";
import {
  configuredPatientHost,
  PATIENT_MOBILE_API_PREFIX,
  PATIENT_MOBILE_API_ROUTES,
} from "./patient-host";

/**
 * BFF of the MobiMedical app (flag eva.patient_mobile_auth = env
 * EVA_PATIENT_MOBILE_AUTH_ENABLED, off by default). The app holds two opaque
 * tokens bound to its device_id; every flow runs through the very same web BFF
 * (createPatientAuthResponse: same OTP/PIN rules, RPC/FUNCTIONS allowlist and
 * x-eva-patient-proof). The values the web keeps in __Host- cookies live here in
 * a server-side jar sealed with AES-256-GCM, so the Supabase JWT and the device
 * trust token never reach the app. Contract: docs/contrato-mobile.md.
 */
export const PATIENT_MOBILE_PREFIX = PATIENT_MOBILE_API_PREFIX;
export const PATIENT_MOBILE_PATHS = PATIENT_MOBILE_API_ROUTES;
const GET_PATHS = new Set(["/session", "/legal/current"]);
/** RPCs (owned by F2) reachable only through their dedicated mobile routes. */
export const PATIENT_MOBILE_PUSH_REGISTER_RPC = "eva_patient_push_device_register";
export const PATIENT_MOBILE_PUSH_UNREGISTER_RPC = "eva_patient_push_device_unregister";
const MOBILE_ONLY_RPC: ReadonlySet<string> = new Set([
  PATIENT_MOBILE_PUSH_REGISTER_RPC,
  PATIENT_MOBILE_PUSH_UNREGISTER_RPC,
]);

export const ACCESS_TTL_SECONDS = 15 * 60;
const FLOW_TTL_SECONDS = 60 * 60;
const ACTIVE_TTL_SECONDS = 30 * 86400;
const DEFAULT_PENDING_DAYS = 7;
const RATE_WINDOW_SECONDS = 10 * 60;
/**
 * Attempts per 10 minutes: per route + CPF + device_id, per device_id and per IP (credential
 * routes). refreshIp and unlockIp are wider than ip because a whole carrier NAT renews and
 * unlocks behind one address, every 15 minutes, with a session that is already proven.
 */
export const MOBILE_RATE_LIMITS = {
  cpf: 10,
  device: 30,
  ip: 120,
  refresh: 60,
  refreshIp: 600,
  unlockIp: 600,
} as const;
/** Routes whose web 401 can be a refused code while the session is fine. */
const WEB_401_BUSINESS_CODE: Readonly<Record<string, string>> = {
  "/phone/verify": "otp_invalid",
  "/pin": "pin_otp_required",
};
const CREDENTIAL_PATHS = new Set([
  "/otp/request",
  "/otp/verify",
  "/pin",
  "/pin/login",
  "/registration/complete",
]);
const TRUST_COOKIE = "__Host-eva-patient-trust";
const REGISTRATION_COOKIE = "__Host-eva-patient-registration";
const COOKIE_NAME = /^__Host-eva-patient-[a-z-]{3,40}$/;
const COOKIE_VALUE = /^[A-Za-z0-9_.-]{0,1600}$/;
const ACCESS_TOKEN = /^mat_[A-Za-z0-9_-]{43}$/;
const REFRESH_TOKEN = /^mrt_[A-Za-z0-9_-]{43}$/;
const DEVICE_ID = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;
const APP_VERSION = /^(\d{1,4})\.(\d{1,4})\.(\d{1,6})$/;

type RecordValue = Record<string, unknown>;
type CookieEntry = { value: string; expiresAt: number };
type PendingRegistration = {
  fullName: string;
  cpf: string;
  phone: string;
  pin: string;
  companyCnpj?: string;
  companyDetails?: unknown;
  phoneTail?: string;
};
type Jar = { cookies: Record<string, CookieEntry>; pending?: PendingRegistration };
type SessionState = "flow" | "pending_verification" | "active";
type MobileSession = {
  id: string;
  state: SessionState;
  userId: string | null;
  jar: Jar;
  jarVersion: number;
  accessHash: string;
  jarKey: string;
};
function accountErasureCompleted(body: RecordValue) {
  const data = body.data as RecordValue | undefined;
  const resolution = data?.resolution as RecordValue | undefined;
  return resolution?.state === "COMPLETED";
}

function isUuidValue(value: unknown): value is string {
  return typeof value === "string" && /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(value);
}
export type MobileTokens = {
  accessToken: string;
  accessExpiresIn: number;
  refreshToken: string;
  refreshExpiresIn: number;
};
type Options = {
  env?: NodeJS.ProcessEnv;
  fetchImpl?: typeof fetch;
  defer?: (task: Promise<void>) => void;
  now?: () => number;
};

class MobileFailure extends Error {
  constructor(
    public status: number,
    public code: string,
    public extra: RecordValue = {},
  ) {
    super(code);
  }
}

function compareVersions(a: string, b: string): number {
  const left = a.split(".").map(Number);
  const right = b.split(".").map(Number);
  for (let index = 0; index < 3; index += 1) {
    if (left[index] !== right[index]) return left[index] < right[index] ? -1 : 1;
  }
  return 0;
}

function parseSetCookie(header: string): { name: string; value: string; maxAge: number } | null {
  const [pair, ...attributes] = header.split(";").map((part) => part.trim());
  const separator = pair.indexOf("=");
  if (separator < 1) return null;
  const name = pair.slice(0, separator);
  const value = pair.slice(separator + 1);
  if (!COOKIE_NAME.test(name) || !COOKIE_VALUE.test(value)) return null;
  const age = attributes.find((part) => /^max-age=/i.test(part));
  const maxAge = age ? Number(age.slice(8)) : 0;
  return { name, value, maxAge: Number.isFinite(maxAge) ? maxAge : 0 };
}

function setCookieHeaders(response: Response): string[] {
  const headers = response.headers as Headers & { getSetCookie?: () => string[] };
  if (typeof headers.getSetCookie === "function") return headers.getSetCookie();
  const joined = response.headers.get("set-cookie");
  return joined ? joined.split(/,(?=\s*__Host-)/) : [];
}

async function readJsonBody(request: Request): Promise<RecordValue> {
  if (!request.headers.get("content-type")?.toLowerCase().startsWith("application/json"))
    throw new MobileFailure(400, "invalid_request");
  if (Number(request.headers.get("content-length") ?? 0) > 16_384 || !request.body)
    throw new MobileFailure(400, "invalid_request");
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
        throw new MobileFailure(400, "invalid_request");
      }
      chunks.push(part.value);
    }
  } finally {
    reader.releaseLock();
  }
  let parsed: unknown;
  try {
    parsed = JSON.parse(Buffer.concat(chunks).toString("utf8"));
  } catch {
    throw new MobileFailure(400, "invalid_request");
  }
  if (!parsed || typeof parsed !== "object" || Array.isArray(parsed))
    throw new MobileFailure(400, "invalid_request");
  return parsed as RecordValue;
}

function onlyKeys(body: RecordValue, allowed: string[]) {
  if (Object.keys(body).some((key) => !allowed.includes(key)))
    throw new MobileFailure(400, "invalid_request");
}

function logMobileFailure(path: string, code: string) {
  // Path and a fixed code only: never the body, CPF, phone, PIN or token.
  console.warn(JSON.stringify({ event: "patient_mobile_failure", path, code }));
}

/** Mobile-only BFF in front of the web patient BFF. */
export async function createPatientMobileResponse(
  request: Request,
  options: Options = {},
): Promise<Response> {
  const env = options.env ?? process.env;
  const fetchImpl = options.fetchImpl ?? fetch;
  const defer = options.defer ?? ((task: Promise<void>) => void task.catch(() => undefined));
  const now = options.now ?? Date.now;
  const patientHost = configuredPatientHost(env);
  const url = new URL(request.url);
  const path = url.pathname.slice(PATIENT_MOBILE_PREFIX.length);
  let issued: MobileTokens | null = null;
  const respond = (body: RecordValue, status = 200) => {
    const payload = issued ? { ...body, tokens: issued } : body;
    return new Response(JSON.stringify(payload), {
      status,
      headers: {
        "cache-control": "no-store, max-age=0",
        pragma: "no-cache",
        "content-type": "application/json",
        "x-content-type-options": "nosniff",
        vary: "Authorization",
      },
    });
  };

  if (
    (request.headers.get("host") ?? url.host) !== patientHost ||
    !(
      url.protocol === "https:" ||
      (url.protocol === "http:" &&
        request.headers.get("host") === patientHost &&
        request.headers.get("x-forwarded-proto") === "https")
    ) ||
    !PATIENT_MOBILE_PATHS.has(path)
  )
    return respond({ error: "not_found" }, 404);
  if (env.EVA_PATIENT_MOBILE_AUTH_ENABLED !== "true" || env.EVA_PATIENT_AUTH_ENABLED !== "true")
    return path === "/session" && request.method === "GET"
      ? respond({ enabled: false, state: "anonymous" })
      : respond({ error: "not_found" }, 404);
  if (request.method !== (GET_PATHS.has(path) ? "GET" : "POST"))
    return respond({ error: "method_not_allowed" }, 405);
  // A native app sends no Origin and no Fetch Metadata. A browser always does,
  // so a page elsewhere can never drive this cookie-less surface.
  if (request.headers.has("origin") || request.headers.has("sec-fetch-site"))
    return respond({ error: "client_denied" }, 403);
  const appVersion = request.headers.get("x-app-version") ?? "";
  const appVariant = request.headers.get("x-app-variant") ?? "";
  const deviceId = (request.headers.get("x-device-id") ?? "").toLowerCase();
  const variants = (env.EVA_PATIENT_MOBILE_VARIANTS ?? "mobimedical")
    .split(",")
    .map((value) => value.trim())
    .filter(Boolean);
  if (!APP_VERSION.test(appVersion) || !variants.includes(appVariant) || !DEVICE_ID.test(deviceId))
    return respond({ error: "invalid_client" }, 400);
  const minVersion = APP_VERSION.test(env.EVA_PATIENT_MOBILE_MIN_VERSION ?? "")
    ? (env.EVA_PATIENT_MOBILE_MIN_VERSION as string)
    : "1.0.0";
  if (compareVersions(appVersion, minVersion) < 0)
    return respond({ error: "app_update_required", minVersion }, 426);

  const supabaseUrl = env.SUPABASE_URL ?? env.VITE_SUPABASE_URL;
  const serviceKey = env.EVA_PATIENT_AUTH_SERVICE_KEY ?? env.SUPABASE_SERVICE_ROLE_KEY;
  const pepper = env.EVA_PATIENT_AUTH_PEPPER ?? "";
  const encryptionKey = env.EVA_PATIENT_AUTH_ENCRYPTION_KEY ?? "";
  if (
    !supabaseUrl ||
    !serviceKey ||
    pepper.length < 32 ||
    !/^[A-Za-z0-9+/]{43}=$/.test(encryptionKey)
  )
    return respond({ error: "patient_auth_unavailable" }, 503);
  const digest = (purpose: string, value: string) => patientAuthDigest(pepper, purpose, value);
  const deviceHash = digest("mobile-device", deviceId);
  const clientIp = trustedPatientClientIp(request, env);
  const pendingDays = Number(env.EVA_PATIENT_MOBILE_PENDING_DAYS ?? DEFAULT_PENDING_DAYS);
  const pendingTtl =
    Math.min(Math.max(Number.isFinite(pendingDays) ? pendingDays : DEFAULT_PENDING_DAYS, 1), 30) *
    86400;
  const serviceHeaders = {
    apikey: serviceKey,
    ...(!serviceKey.startsWith("sb_secret_") ? { authorization: `Bearer ${serviceKey}` } : {}),
    "content-type": "application/json",
  };
  const command = async (action: string, payload: RecordValue): Promise<RecordValue> => {
    const response = await fetchImpl(
      `${supabaseUrl}/rest/v1/rpc/eva_patient_mobile_session_command`,
      {
        method: "POST",
        headers: serviceHeaders,
        body: JSON.stringify({ p_action: action, p_payload: payload }),
        redirect: "error",
        signal: AbortSignal.timeout(10_000),
      },
    );
    if (!response.ok) throw new MobileFailure(503, "patient_auth_unavailable");
    const data: unknown = await response.json();
    if (!data || typeof data !== "object" || Array.isArray(data))
      throw new MobileFailure(503, "patient_auth_unavailable");
    return data as RecordValue;
  };
  const sealJar = (sessionKey: string, jar: Jar) =>
    sealPatientValue(jar, encryptionKey, `jar:${sessionKey}:${deviceHash}`);
  const openJar = (sessionKey: string, sealed: unknown, boundDevice = deviceHash): Jar => {
    if (typeof sealed !== "string") throw new MobileFailure(401, "access_token_invalid");
    try {
      const value = openPatientValue(sealed, encryptionKey, `jar:${sessionKey}:${boundDevice}`);
      if (!value || typeof value !== "object" || Array.isArray(value)) throw new Error("jar");
      const jar = value as Jar;
      if (!jar.cookies || typeof jar.cookies !== "object") throw new Error("jar");
      return jar;
    } catch {
      throw new MobileFailure(401, "access_token_invalid");
    }
  };
  const newTokens = (refreshTtl: number) => {
    const accessToken = `mat_${newBrowserToken()}`;
    const refreshToken = `mrt_${newBrowserToken()}`;
    return {
      tokens: {
        accessToken,
        accessExpiresIn: ACCESS_TTL_SECONDS,
        refreshToken,
        refreshExpiresIn: refreshTtl,
      } satisfies MobileTokens,
      accessHash: digest("mobile-access", accessToken),
      refreshHash: digest("mobile-refresh", refreshToken),
    };
  };
  /** mode "check" only reads the budget, "record" only spends it (see /pin/login). */
  const rateLimit = async (bucket: string, limit: number, mode?: "check" | "record") => {
    const result = await command("rate", {
      bucket_hash: digest("mobile-rate", bucket),
      limit,
      window: RATE_WINDOW_SECONDS,
      ...(mode ? { mode } : {}),
    });
    if (result.allowed !== true) throw new MobileFailure(429, "mobile_rate_limited");
  };
  const ttlFor = (state: SessionState) =>
    state === "active"
      ? ACTIVE_TTL_SECONDS
      : state === "pending_verification"
        ? pendingTtl
        : FLOW_TTL_SECONDS;

  // The session row this request already owns, if any. The jar key is a random
  // id chosen on creation and sealed into the row's AAD with the device hash.
  let session: MobileSession | null = null;
  let jar: Jar = { cookies: {} };
  let jarChanged = false;
  // Names the web BFF cleared in this request (used by the merge in persist).
  const removed = new Set<string>();

  /** Runs one request through the web BFF with this session's cookie jar. */
  const forward = async (
    webPath: string,
    body?: RecordValue,
    extraRpc?: ReadonlySet<string>,
  ): Promise<{ status: number; body: RecordValue }> => {
    const nowSeconds = now() / 1000;
    const cookieHeader = Object.entries(jar.cookies)
      .filter(([, entry]) => entry.expiresAt > nowSeconds)
      .map(([name, entry]) => `${name}=${entry.value}`)
      .join("; ");
    const headers = new Headers({
      host: patientHost,
      origin: `https://${patientHost}`,
      "sec-fetch-site": "same-origin",
      "user-agent": `${(request.headers.get("user-agent") ?? "").slice(0, 400)} EvaMobile/${appVariant}/${appVersion}`,
    });
    if (cookieHeader) headers.set("cookie", cookieHeader);
    const ipHeader = env.EVA_PATIENT_AUTH_TRUSTED_IP_HEADER?.trim();
    if (ipHeader && clientIp) headers.set(ipHeader, clientIp);
    if (body) headers.set("content-type", "application/json");
    const internal = new Request(`https://${patientHost}/api/patient-auth${webPath}`, {
      method: body ? "POST" : "GET",
      headers,
      ...(body ? { body: JSON.stringify(body) } : {}),
    });
    const response = await createPatientAuthResponse(internal, {
      env,
      fetchImpl,
      defer,
      ...(extraRpc ? { additionalRpc: extraRpc } : {}),
    });
    for (const header of setCookieHeaders(response)) {
      const parsed = parseSetCookie(header);
      if (!parsed) continue;
      if (parsed.maxAge <= 0 || !parsed.value) {
        delete jar.cookies[parsed.name];
        removed.add(parsed.name);
      } else
        jar.cookies[parsed.name] = { value: parsed.value, expiresAt: nowSeconds + parsed.maxAge };
      jarChanged = true;
    }
    let parsedBody: RecordValue = {};
    try {
      const value: unknown = await response.json();
      if (value && typeof value === "object" && !Array.isArray(value))
        parsedBody = value as RecordValue;
    } catch {
      parsedBody = {};
    }
    return { status: response.status, body: parsedBody };
  };
  const desiredState = (): SessionState =>
    jar.pending ? "pending_verification" : jar.cookies[TRUST_COOKIE] ? "active" : "flow";
  const userIdFrom = (body: RecordValue) => {
    const user = body.user as RecordValue | undefined;
    return user && isUuidValue(user.id) ? user.id : null;
  };
  /** Creates, updates or rotates the session row after the flow ran. */
  const persist = async (options: { userId?: string | null; rotate?: boolean } = {}) => {
    const state = desiredState();
    if (!session) {
      const meaningful = Object.keys(jar.cookies).some(
        (name) => name !== "__Host-eva-patient-browser",
      );
      if (!meaningful && !jar.pending) return;
      const sessionKey = newBrowserToken();
      const pair = newTokens(ttlFor(state));
      const created = await command("create", {
        device_hash: deviceHash,
        state,
        user_id: options.userId ?? null,
        jar: `${sessionKey}~${sealJar(sessionKey, jar)}`,
        access_hash: pair.accessHash,
        access_ttl: ACCESS_TTL_SECONDS,
        refresh_hash: pair.refreshHash,
        refresh_ttl: ttlFor(state),
      });
      if (!isUuidValue(created.session_id))
        throw new MobileFailure(503, "patient_auth_unavailable");
      issued = pair.tokens;
      return;
    }
    const current: MobileSession = session;
    const stateChanged = state !== current.state;
    if (jarChanged || stateChanged || options.userId) {
      const sessionKey = current.jarKey;
      let saved = await command("save", {
        session_id: current.id,
        jar_version: current.jarVersion,
        jar: `${sessionKey}~${sealJar(sessionKey, jar)}`,
        state,
        ...(options.userId ? { user_id: options.userId } : {}),
        ...(stateChanged ? { refresh_ttl: ttlFor(state) } : {}),
      });
      if (saved.saved !== true) {
        // Another request of this app saved first: keep its jar, apply ours on top.
        const latest = await command("authenticate", {
          access_hash: current.accessHash,
          device_hash: deviceHash,
        });
        if (latest.state !== "valid") throw new MobileFailure(401, "access_token_invalid");
        const fresh = openJar(sessionKey, String(latest.jar).split("~")[1]);
        const merged: Jar = {
          cookies: { ...fresh.cookies, ...jar.cookies },
          ...(jar.pending ? { pending: jar.pending } : {}),
        };
        for (const name of Object.keys(fresh.cookies))
          if (!(name in jar.cookies) && removed.has(name)) delete merged.cookies[name];
        jar = merged;
        saved = await command("save", {
          session_id: current.id,
          jar_version: Number(latest.jar_version),
          jar: `${sessionKey}~${sealJar(sessionKey, jar)}`,
          state: desiredState(),
          ...(options.userId ? { user_id: options.userId } : {}),
          ...(stateChanged ? { refresh_ttl: ttlFor(desiredState()) } : {}),
        });
        if (saved.saved !== true) throw new MobileFailure(503, "patient_auth_unavailable");
      }
    }
    // Privilege changed (signed in, other account on this session, account
    // confirmed, PIN replaced): new token pair, so a token seen before the change
    // is worthless afterwards.
    const userChanged = Boolean(
      options.userId && current.userId && options.userId !== current.userId,
    );
    if (options.rotate || userChanged || (stateChanged && state === "active")) {
      const pair = newTokens(ttlFor(state));
      const rotated = await command("rotate", {
        session_id: current.id,
        access_hash: pair.accessHash,
        access_ttl: ACCESS_TTL_SECONDS,
        refresh_hash: pair.refreshHash,
        refresh_ttl: ttlFor(state),
      });
      if (rotated.rotated !== true) throw new MobileFailure(401, "authentication_required");
      issued = pair.tokens;
    }
  };
  try {
    let body: RecordValue = {};
    if (request.method === "POST") body = await readJsonBody(request);

    if (path === "/legal/current") {
      return respond({
        privacy: {
          versionId: PATIENT_PRIVACY_POLICY.versionId,
          effectiveAt: PATIENT_PRIVACY_POLICY.effectiveAt,
          contentSha256: PATIENT_PRIVACY_POLICY.contentSha256,
          markdown: PATIENT_PRIVACY_POLICY.markdown,
        },
        terms: {
          versionId: PATIENT_TERMS_OF_USE.versionId,
          effectiveAt: PATIENT_TERMS_OF_USE.effectiveAt,
          contentSha256: PATIENT_TERMS_OF_USE.contentSha256,
          markdown: PATIENT_TERMS_OF_USE.markdown,
        },
      });
    }

    if (path === "/refresh") {
      onlyKeys(body, ["refreshToken"]);
      if (typeof body.refreshToken !== "string" || !REFRESH_TOKEN.test(body.refreshToken))
        throw new MobileFailure(401, "session_revoked");
      // IP first, as on the credential routes: device_id is chosen by the caller, so on its
      // own every new value would be a new budget and a new row.
      await rateLimit(`refresh:ip:${clientIp ?? "unknown"}`, MOBILE_RATE_LIMITS.refreshIp);
      await rateLimit(`refresh:device:${deviceId}`, MOBILE_RATE_LIMITS.refresh);
      const accessToken = `mat_${newBrowserToken()}`;
      const refreshToken = `mrt_${newBrowserToken()}`;
      const result = await command("refresh", {
        refresh_hash: digest("mobile-refresh", body.refreshToken),
        device_hash: deviceHash,
        access_hash: digest("mobile-access", accessToken),
        access_ttl: ACCESS_TTL_SECONDS,
        new_refresh_hash: digest("mobile-refresh", refreshToken),
        refresh_ttl: ACTIVE_TTL_SECONDS,
      });
      if (result.state === "reused") {
        // A rotated refresh token came back: stolen or copied. The session is
        // already revoked; also end the native session it held. The replay may
        // come from another device, so the jar opens with the row's own device.
        logMobileFailure(path, "refresh_reuse");
        const raw = typeof result.jar === "string" ? result.jar : "";
        const [sessionKey, sealed] = raw.split("~");
        if (sessionKey && sealed) {
          try {
            jar = openJar(
              sessionKey,
              sealed,
              typeof result.device_hash === "string" ? result.device_hash : deviceHash,
            );
            if (jar.cookies[TRUST_COOKIE]) await forward("/logout", {});
          } catch {
            // The row is revoked either way.
          }
        }
        throw new MobileFailure(401, "session_revoked");
      }
      if (result.state !== "rotated") throw new MobileFailure(401, "session_revoked");
      const refreshExpiresAt = Date.parse(String(result.refresh_expires_at));
      issued = {
        accessToken,
        accessExpiresIn: ACCESS_TTL_SECONDS,
        refreshToken,
        refreshExpiresIn: Number.isFinite(refreshExpiresAt)
          ? Math.max(0, Math.floor((refreshExpiresAt - now()) / 1000))
          : ACTIVE_TTL_SECONDS,
      };
      return respond({ ok: true });
    }

    const authorization = request.headers.get("authorization");
    if (authorization !== null) {
      const token = authorization.startsWith("Bearer ") ? authorization.slice(7) : "";
      if (!ACCESS_TOKEN.test(token)) throw new MobileFailure(401, "access_token_invalid");
      const accessHash = digest("mobile-access", token);
      const found = await command("authenticate", {
        access_hash: accessHash,
        device_hash: deviceHash,
        // Ending a session must work after its 15 minutes: an app that logs out with an old
        // token would otherwise leave the session alive on the server.
        ...(path === "/logout" ? { allow_expired: true } : {}),
      });
      if (found.state === "expired") throw new MobileFailure(401, "access_token_expired");
      if (found.state !== "valid" || !isUuidValue(found.session_id))
        throw new MobileFailure(401, "access_token_invalid");
      const [jarKey, sealed] = String(found.jar ?? "").split("~");
      if (!jarKey || !sealed) throw new MobileFailure(401, "access_token_invalid");
      jar = openJar(jarKey, sealed);
      const state = found.session_state;
      session = {
        id: found.session_id,
        state: state === "pending_verification" || state === "active" ? state : "flow",
        userId: isUuidValue(found.user_id) ? found.user_id : null,
        jar,
        jarVersion: Number(found.jar_version),
        accessHash,
        jarKey,
      };
    }
    const current = session as MobileSession | null;
    const pending = current?.state === "pending_verification" ? jar.pending : undefined;
    let cpfBucket: string | null = null;

    if (CREDENTIAL_PATHS.has(path)) {
      // IP first: it is the one key the caller cannot change, so a client that
      // rotates device_id past its IP budget adds no more rate rows.
      const unlocking = path === "/pin/login" && current?.state === "active";
      await rateLimit(
        `${unlocking ? "unlock" : "credential"}:ip:${clientIp ?? "unknown"}`,
        unlocking ? MOBILE_RATE_LIMITS.unlockIp : MOBILE_RATE_LIMITS.ip,
      );
      await rateLimit(`credential:device:${deviceId}`, MOBILE_RATE_LIMITS.device);
      // A pending account is limited by its own CPF, whatever the body claims.
      const rawCpf =
        pending?.cpf ??
        (typeof body.cpf === "string"
          ? body.cpf
          : typeof body.identifier === "string"
            ? body.identifier
            : "");
      const cpf = rawCpf.replace(/\D/g, "");
      // Route and device in the key: nobody spends the budget of someone else's CPF, and asking
      // for a code never blocks the PIN. On /pin/login only a wrong PIN spends it (recorded
      // there). The portal lock counts the failures of a CPF from any device: a device with a
      // live session of that CPF answers only for its own (20261106130000); anyone else gets
      // 429 pin_locked, which a WhatsApp code lifts.
      if (cpf) {
        cpfBucket = `credential:cpf:${path}:${cpf}:${deviceId}`;
        await rateLimit(
          cpfBucket,
          MOBILE_RATE_LIMITS.cpf,
          path === "/pin/login" ? "check" : undefined,
        );
      }
    }

    const requireActive = () => {
      if (!current) throw new MobileFailure(401, "authentication_required");
      if (current.state === "pending_verification")
        throw new MobileFailure(403, "verification_required");
      if (current.state !== "active") throw new MobileFailure(401, "authentication_required");
      return current;
    };
    /** phone_required has no user id, so the owner check of the session save cannot run. */
    const releasePush = () => command("release_push", { device_hash: deviceHash });
    /** A web answer, with the mobile meaning of 401 on credential routes. */
    const relay = async (
      result: { status: number; body: RecordValue },
      credentialCode?: string,
      persistOptions: { rotate?: boolean } = {},
    ) => {
      if (result.status === 401 && credentialCode) {
        await persist();
        throw new MobileFailure(400, credentialCode);
      }
      if (result.status === 401) {
        // The web BFF answers 401 for a session that ended and for the 15-minute PIN lock alike.
        // Only the first one may drop the app's tokens.
        const web = await forward("/session");
        if (web.body.state === "locked") {
          await persist();
          throw new MobileFailure(423, "session_locked", {
            pinConfigured: web.body.pinConfigured === true,
          });
        }
        if (web.status >= 500) throw new MobileFailure(503, "patient_auth_unavailable");
        if (web.body.state === "anonymous" && current?.state === "active")
          await command("revoke", { session_id: current.id, reason: "web_session_ended" });
        const code = WEB_401_BUSINESS_CODE[path];
        if (code && (web.body.state === "authenticated" || web.body.state === "phone_required")) {
          await persist();
          throw new MobileFailure(400, code);
        }
        throw new MobileFailure(401, "authentication_required");
      }
      const userId = userIdFrom(result.body);
      await persist({ userId, ...persistOptions });
      if (result.body.state === "phone_required") await releasePush();
      return respond(result.body, result.status);
    };

    if (path === "/session") {
      if (!current) return respond({ enabled: true, state: "anonymous" });
      if (pending)
        return respond({
          enabled: true,
          state: "pending_verification",
          pinConfigured: false,
          ...(pending.phoneTail ? { phoneTail: pending.phoneTail } : {}),
        });
      if (current.state !== "active") return respond({ enabled: true, state: "anonymous" });
      const result = await forward("/session");
      if (result.body.state === "anonymous") {
        await command("revoke", { session_id: current.id, reason: "web_session_ended" });
        return respond(result.body, result.status);
      }
      await persist({ userId: userIdFrom(result.body) });
      return respond(result.body, result.status);
    }

    if (path === "/logout") {
      if (current) {
        if (current.state === "active") {
          // Unlink the device while the native session still carries a valid JWT. A failure
          // (expired session, RPC down) never blocks the logout.
          await forward(
            "/proxy",
            {
              kind: "rpc",
              name: PATIENT_MOBILE_PUSH_UNREGISTER_RPC,
              args: { p_device_hash: deviceHash },
            },
            MOBILE_ONLY_RPC,
          ).catch(() => undefined);
          await forward("/logout", {}).catch(() => undefined);
        }
        await command("revoke", { session_id: current.id, reason: "logout" });
      }
      return respond({ ok: true });
    }

    if (path === "/company/lookup") {
      const result = await forward("/company/lookup", body);
      return respond(result.body, result.status);
    }

    if (path === "/registration/start") {
      // Field check only, no side effect: the wizard learns which field to fix.
      onlyKeys(body, ["fullName", "cpf", "phone"]);
      const fullName = typeof body.fullName === "string" ? body.fullName.trim() : "";
      if (fullName.length < 3 || fullName.length > 160 || !/\p{L}/u.test(fullName))
        throw new MobileFailure(400, "registration_name_invalid");
      if (typeof body.cpf !== "string" || !isValidCpf(body.cpf.replace(/\D/g, "")))
        throw new MobileFailure(400, "registration_cpf_invalid");
      const phone = patientWhatsAppPhone(typeof body.phone === "string" ? body.phone : "");
      if (!phone.ok)
        throw new MobileFailure(
          400,
          phone.reason === "landline"
            ? "registration_phone_landline"
            : "registration_phone_invalid",
        );
      return respond({ ok: true });
    }

    if (path === "/registration/complete") {
      // The app creates the account first (pending_verification) and confirms the
      // WhatsApp right after (otp/request + otp/verify). Until then the token
      // opens nothing but session, otp, legal, deletion and logout.
      onlyKeys(body, [
        "fullName",
        "cpf",
        "phone",
        "pin",
        "pinConfirmation",
        "privacy",
        "terms",
        "companyCnpj",
        "companyDetails",
      ]);
      if (current?.state === "active") throw new MobileFailure(409, "already_authenticated");
      const privacy = body.privacy as RecordValue | undefined;
      const terms = body.terms as RecordValue | undefined;
      if (
        privacy?.versionId !== PATIENT_PRIVACY_POLICY.versionId ||
        privacy?.contentSha256 !== PATIENT_PRIVACY_POLICY.contentSha256 ||
        privacy?.accepted !== true
      )
        throw new MobileFailure(409, "policy_version_changed");
      if (
        terms?.versionId !== PATIENT_TERMS_OF_USE.versionId ||
        terms?.contentSha256 !== PATIENT_TERMS_OF_USE.contentSha256 ||
        terms?.accepted !== true
      )
        throw new MobileFailure(409, "terms_version_changed");
      if (!isPatientPin(body.pin) || body.pinConfirmation !== body.pin)
        throw new MobileFailure(400, "invalid_request");
      if (isTrivialPatientPin(body.pin)) throw new MobileFailure(400, "pin_too_simple");
      if ("companyDetails" in body && !("companyCnpj" in body))
        throw new MobileFailure(400, "invalid_request");
      try {
        if ("companyCnpj" in body) normalizePatientCompanyCnpj(String(body.companyCnpj));
        if ("companyDetails" in body) normalizePatientCompanyDeclaration(body.companyDetails);
      } catch {
        throw new MobileFailure(400, "invalid_request");
      }
      const fullName = typeof body.fullName === "string" ? body.fullName.trim() : "";
      const cpf = typeof body.cpf === "string" ? body.cpf.replace(/\D/g, "") : "";
      const phone = typeof body.phone === "string" ? body.phone : "";
      // The web start checks name, CPF and phone again and sends the first code.
      const started = await forward("/registration/start", { fullName, cpf, phone });
      if (started.status >= 400) {
        await persist();
        throw new MobileFailure(started.status, String(started.body.error ?? "invalid_request"));
      }
      const phoneTail =
        typeof started.body.phoneTail === "string" && /^\d{2}$/.test(started.body.phoneTail)
          ? started.body.phoneTail
          : undefined;
      jar.pending = {
        fullName,
        cpf,
        phone,
        pin: body.pin,
        ...("companyCnpj" in body ? { companyCnpj: String(body.companyCnpj) } : {}),
        ...("companyDetails" in body ? { companyDetails: body.companyDetails } : {}),
        ...(phoneTail ? { phoneTail } : {}),
      };
      jarChanged = true;
      await persist();
      return respond(
        {
          enabled: true,
          state: "pending_verification",
          pinConfigured: false,
          ...(phoneTail ? { phoneTail } : {}),
        },
        202,
      );
    }

    if (path === "/otp/request" && pending) {
      onlyKeys(body, []);
      // Resend while the 10-minute reservation lives; a fresh one after that.
      const resend = Boolean(jar.cookies[REGISTRATION_COOKIE]?.expiresAt > now() / 1000);
      const result = await forward("/registration/start", {
        fullName: pending.fullName,
        cpf: pending.cpf,
        phone: pending.phone,
        ...(resend ? { resend: true } : {}),
      });
      await persist();
      if (result.status >= 400)
        throw new MobileFailure(result.status, String(result.body.error ?? "invalid_request"));
      return respond({ ok: true }, 202);
    }

    if (path === "/otp/verify" && pending && current) {
      onlyKeys(body, ["code", "cpf"]);
      if (typeof body.code !== "string" || !/^\d{6}$/.test(body.code))
        throw new MobileFailure(400, "invalid_request");
      const completed = await forward("/registration/complete", {
        fullName: pending.fullName,
        cpf: pending.cpf,
        phone: pending.phone,
        otp: body.code,
        ...(pending.companyCnpj ? { companyCnpj: pending.companyCnpj } : {}),
        ...(pending.companyDetails !== undefined ? { companyDetails: pending.companyDetails } : {}),
      });
      if (completed.status === 409) {
        // The CPF is already a confirmed account elsewhere: neutral conflict,
        // and this pending account is dropped.
        await command("revoke", { session_id: current.id, reason: "registration_conflict" });
        throw new MobileFailure(409, "registration_conflict");
      }
      if (completed.status === 401) {
        await persist();
        throw new MobileFailure(400, "otp_invalid");
      }
      if (completed.status < 400 && completed.body.state === "phone_required") {
        // An old account without phone: the code signed in, and the pending data typed here
        // never applies to it. The session is now that account's; it must confirm a phone.
        delete jar.pending;
        jarChanged = true;
        await persist();
        await releasePush();
        return respond(completed.body);
      }
      if (completed.status >= 400 || completed.body.state !== "authenticated") {
        await persist();
        throw new MobileFailure(
          completed.status >= 400 ? completed.status : 503,
          String(completed.body.error ?? "patient_auth_unavailable"),
        );
      }
      const pin = pending.pin;
      delete jar.pending;
      jarChanged = true;
      const setup = { pin: false, privacy: false, terms: false };
      // A code that proved an existing account signs into it as is: its PIN and
      // consents are never replaced by what was typed here.
      if (completed.body.existingAccount !== true) {
        const pinResult = await forward("/pin", { pin, confirmation: pin });
        setup.pin = pinResult.status === 200;
        const privacyResult = await forward("/privacy/accept", {
          versionId: PATIENT_PRIVACY_POLICY.versionId,
          contentSha256: PATIENT_PRIVACY_POLICY.contentSha256,
          accepted: true,
        });
        setup.privacy = privacyResult.status === 200;
        const termsResult = await forward("/terms/accept", {
          versionId: PATIENT_TERMS_OF_USE.versionId,
          contentSha256: PATIENT_TERMS_OF_USE.contentSha256,
          accepted: true,
        });
        setup.terms = termsResult.status === 200;
      }
      const latest = await forward("/session");
      await persist({ userId: userIdFrom(latest.body) ?? userIdFrom(completed.body) });
      return respond({
        ...latest.body,
        completed: true,
        ...(completed.body.existingAccount === true ? { existingAccount: true } : {}),
        setup,
      });
    }

    if (path === "/otp/request") {
      onlyKeys(body, ["identifier"]);
      return await relay(await forward("/otp/request", body));
    }
    if (path === "/otp/verify") {
      onlyKeys(body, ["code", "cpf"]);
      if (!current) throw new MobileFailure(400, "otp_invalid");
      return await relay(await forward("/otp/verify", body), "otp_invalid");
    }
    if (path === "/pin/login") {
      onlyKeys(body, ["cpf", "pin"]);
      if (current?.state === "pending_verification")
        throw new MobileFailure(403, "verification_required");
      const result = await forward("/pin/login", body);
      if (result.status === 401 && cpfBucket)
        await rateLimit(cpfBucket, MOBILE_RATE_LIMITS.cpf, "record");
      return await relay(result, "pin_invalid");
    }

    if (path === "/privacy/accept" || path === "/terms/accept") {
      onlyKeys(body, ["versionId", "contentSha256", "accepted"]);
      if (pending) {
        const document = path === "/privacy/accept" ? PATIENT_PRIVACY_POLICY : PATIENT_TERMS_OF_USE;
        if (
          body.versionId !== document.versionId ||
          body.contentSha256 !== document.contentSha256 ||
          body.accepted !== true
        )
          throw new MobileFailure(
            409,
            path === "/privacy/accept" ? "policy_version_changed" : "terms_version_changed",
          );
        // Recorded with the account on confirmation (otp/verify).
        return respond({
          accepted: true,
          versionId: document.versionId,
          contentSha256: document.contentSha256,
          acceptedAt: null,
          pending: true,
        });
      }
      requireActive();
      return await relay(await forward(path, body));
    }

    if (path === "/account/delete-request") {
      onlyKeys(body, ["confirmed", "reason"]);
      if (body.confirmed !== true) throw new MobileFailure(400, "invalid_request");
      if (current && pending) {
        // The web start already created a provisional Auth user and a reservation with the name
        // and the phone: they go too, or "deleted" would be false.
        const registration = jar.cookies[REGISTRATION_COOKIE]?.value;
        const discarded = registration
          ? await command("discard_registration", { token_hash: hashBrowserToken(registration) })
          : { discarded: true };
        // The database refused: the session stays, so the app can ask again.
        if (discarded.failed === true) throw new MobileFailure(503, "patient_auth_unavailable");
        if (jar.cookies[TRUST_COOKIE]) await forward("/logout", {}).catch(() => undefined);
        await command("revoke", { session_id: current.id, reason: "account_deleted" });
        // Not provisional any more: a real account exists, with its own deletion request.
        if (discarded.discarded !== true) throw new MobileFailure(409, "registration_conflict");
        return respond({ status: "deleted" });
      }
      const active = requireActive();
      const result = await forward("/account/delete-request", {
        confirmed: true,
        ...(typeof body.reason === "string" ? { reason: body.reason } : {}),
      });
      if (result.status === 200 && accountErasureCompleted(result.body)) {
        // The database already ended every session in the transaction that erased the account;
        // this closes one opened while it ran. The account is gone either way, so a failure here
        // cannot turn the answer into an error, and nothing is persisted over the revoked row.
        if (active.userId)
          await command("revoke_user", {
            user_id: active.userId,
            reason: "account_deleted",
          }).catch(() => logMobileFailure(path, "account_deleted_revoke_failed"));
        return respond(result.body);
      }
      return await relay(result);
    }

    if (path === "/push/register") {
      onlyKeys(body, ["platform", "pushToken"]);
      if (
        (body.platform !== "ios" && body.platform !== "android") ||
        typeof body.pushToken !== "string" ||
        !/^[\x21-\x7e]{16,512}$/.test(body.pushToken)
      )
        throw new MobileFailure(400, "invalid_request");
      requireActive();
      return await relay(
        await forward(
          "/proxy",
          {
            kind: "rpc",
            name: PATIENT_MOBILE_PUSH_REGISTER_RPC,
            args: {
              p_device_hash: deviceHash,
              p_platform: body.platform,
              p_push_token: body.pushToken,
              p_app_version: appVersion,
              p_app_variant: appVariant,
            },
          },
          MOBILE_ONLY_RPC,
        ),
      );
    }

    if (path === "/proxy") {
      onlyKeys(body, ["kind", "name", "args"]);
      requireActive();
      // Same allowlist as the web: the web BFF checks kind/name/args itself.
      return await relay(await forward("/proxy", body));
    }

    if (path === "/pin") {
      onlyKeys(body, ["pin", "confirmation"]);
      const active = requireActive();
      const result = await forward("/pin", body);
      if (result.status === 200) {
        // A new PIN ends every other app session of the account; this one gets
        // a new token pair.
        const userId = userIdFrom(result.body) ?? active.userId;
        if (userId)
          await command("revoke_user", {
            user_id: userId,
            except_session_id: active.id,
            reason: "pin_changed",
          });
        return await relay(result, undefined, { rotate: true });
      }
      return await relay(result);
    }

    if (path === "/phone/request" || path === "/phone/verify") {
      onlyKeys(body, path === "/phone/request" ? ["phone"] : ["code"]);
      if (!current || current.state !== "active")
        throw new MobileFailure(401, "authentication_required");
      return await relay(await forward(path, body));
    }

    return respond({ error: "not_found" }, 404);
  } catch (error) {
    if (error instanceof MobileFailure) {
      if (error.status >= 500 || error.code === "mobile_rate_limited")
        logMobileFailure(path, error.code);
      return respond({ error: error.code, ...error.extra }, error.status);
    }
    logMobileFailure(path, "exception");
    return respond({ error: "patient_auth_unavailable" }, 503);
  }
}
