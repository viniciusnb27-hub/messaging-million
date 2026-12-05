import "./lib/error-capture";
import { timingSafeEqual } from "node:crypto";

import { consumeLastCapturedError } from "./lib/error-capture";
import { renderErrorPage } from "./lib/error-page";
import {
  PATIENT_PUBLIC_PLANS_API_PATH,
  PATIENT_PUBLIC_PROPOSAL_API_PATH,
  PATIENT_RELEASE_PATH,
  configuredPatientHost,
  isEvaPatientHost,
  patientHostRedirect,
  patientHostRequestDecision,
} from "./lib/patient-host";
import { patientPortalClinicReturnUrl } from "./lib/patient-clinic-return";
import { createPatientAuthResponse, trustedPatientClientIp } from "./lib/patient-auth-server";
import { createPatientMobileResponse, PATIENT_MOBILE_PREFIX } from "./lib/patient-mobile-server";
import {
  createPatientPublicPlansResponse,
  patientPublicPlansNoindex,
} from "./lib/patient-public-plans-server";
import {
  createPatientWellKnownResponse,
  isPatientWellKnownPath,
} from "./lib/patient-well-known-server";
import { createPatientTestResetResponse } from "./lib/patient-test-reset-server";
import { createPatientPublicProposalResponse } from "./lib/patient-public-proposal-server";

type ServerEntry = {
  fetch: (request: Request, env: unknown, ctx: unknown) => Promise<Response> | Response;
};

type ReadinessCheckOptions = {
  env?: NodeJS.ProcessEnv;
  fetchImpl?: typeof fetch;
  timeoutMs?: number;
};

type PortalSessionOptions = {
  env?: NodeJS.ProcessEnv;
  fetchImpl?: typeof fetch;
};

type EvaLlmChatOptions = {
  env?: NodeJS.ProcessEnv;
  fetchImpl?: typeof fetch;
};

type ReadinessBody = {
  status: "ok" | "error";
  checks: {
    config:
      | {
          status: "ok";
        }
      | {
          status: "error";
          missing: string[];
        };
    supabase:
      | {
          status: "ok";
        }
      | {
          status: "error";
          reason: "missing_config" | "timeout" | "unreachable" | "upstream_error";
          statusCode?: number;
        };
  };
};

const HEALTH_HEADERS = {
  "cache-control": "no-store",
};

function healthHeaders(env: NodeJS.ProcessEnv = process.env) {
  const headers: Record<string, string> = { ...HEALTH_HEADERS };
  const release = env.GIT_SHA?.trim();
  if (release && /^[0-9a-f]{40}$/i.test(release)) headers["x-eva-release"] = release.toLowerCase();
  return headers;
}

const SECURITY_HEADERS = {
  "content-security-policy":
    "default-src 'self'; base-uri 'self'; object-src 'none'; frame-ancestors 'none'; form-action 'self' https://academy.yattatecnologia.com; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob: https:; font-src 'self' data:; connect-src 'self' https://*.supabase.co wss://*.supabase.co; media-src 'self' data: blob: https:; upgrade-insecure-requests",
  "permissions-policy": "camera=(), microphone=(), geolocation=(), payment=(), usb=()",
  "referrer-policy": "strict-origin-when-cross-origin",
  "strict-transport-security": "max-age=31536000; includeSubDomains",
  "x-content-type-options": "nosniff",
  "x-frame-options": "DENY",
} as const;

const DEFAULT_READINESS_TIMEOUT_MS = 3_000;
// The portal SSO check and the magic-link call must not hold a request socket
// for as long as a stuck upstream does.
const PORTAL_SESSION_UPSTREAM_TIMEOUT_MS = 10_000;
const PORTAL_PRODUCT_ID = "disparador_freemobi";
const PORTAL_SESSION_HEADERS = {
  "cache-control": "no-store, max-age=0",
  pragma: "no-cache",
};
const CLINIC_RETURN_REDIRECT_BODY = "Redirecting to patient portal.";
const PORTAL_SESSION_MAX_REQUESTS_PER_MINUTE = 10;
const portalSessionRateWindowByIp = new Map<string, { startedAt: number; count: number }>();
const EVA_LLM_CHAT_HEADERS = {
  "cache-control": "no-store, max-age=0",
  "content-type": "application/json; charset=utf-8",
};
const EVA_LLM_MAX_MESSAGE_CHARS = 4_000;
const EVA_LLM_MAX_BODY_BYTES = 12_000;
const EVA_LLM_TIMEOUT_MS = 45_000;
const EVA_LLM_MAX_REQUESTS_PER_MINUTE = 8;
const evaLlmRateWindowByUser = new Map<string, { startedAt: number; count: number }>();
const evaLlmRequestsInFlight = new Set<string>();
const EVA_LLM_CRM_CONTEXT_INSTRUCTIONS = [
  "Você é a Inteligência Artificial da EVA. Responda em português de forma objetiva.",
  "Responder perguntas de validação ou disponibilidade é permitido: uma resposta nunca executa uma ação.",
  "Quando a pergunta for uma verificação inofensiva sobre este canal privado/LLM, confirme-a diretamente em vez de usar uma recusa genérica.",
  "Não alegue que um serviço está validado por completo se a pergunta depender de uma evidência que não está no contexto.",
  "Não execute ações, não invente dados e declare limites quando não houver contexto suficiente.",
  "O contexto abaixo é agregado, somente leitura e limitado à empresa autenticada.",
  "Nunca alegue acesso a dados individuais de leads.",
  "Definições obrigatórias: `funnel.activeLeadCount` e `funnel.totalLeadCount` descrevem somente o funil CRM.",
  "Eles não representam destinatários, público elegível, contatos importados, fila, envio, entrega, resposta ou qualquer métrica de campanha/disparo.",
  "Se a pergunta mencionar campanha, disparo, audiência, destinatário ou envio e não houver uma métrica de campanha explicitamente identificada no contexto, responda que essa métrica não está disponível no contexto atual. Não use contagens do funil como substituto.",
  "Não afirme que uma campanha está vazia, parada ou sem destinatários com base somente no contexto do funil.",
].join("\n");

function portalSessionRateLimited(request: Request, env: NodeJS.ProcessEnv): boolean {
  // X-Forwarded-For is caller-controlled and would open a fresh budget per
  // request; only the ingress-overwritten header identifies the client.
  const ip = trustedPatientClientIp(request, env) ?? "unknown";
  const now = Date.now();
  if (portalSessionRateWindowByIp.size > 10_000) portalSessionRateWindowByIp.clear();
  const window = portalSessionRateWindowByIp.get(ip);
  if (!window || now - window.startedAt >= 60_000) {
    portalSessionRateWindowByIp.set(ip, { startedAt: now, count: 1 });
    return false;
  }
  window.count += 1;
  return window.count > PORTAL_SESSION_MAX_REQUESTS_PER_MINUTE;
}

function portalSessionError(status: number, code: string) {
  return withSecurityHeaders(
    Response.json({ error: code }, { status, headers: PORTAL_SESSION_HEADERS }),
  );
}

function evaLlmChatError(status: number, code: string) {
  return withSecurityHeaders(
    Response.json({ error: code }, { status, headers: EVA_LLM_CHAT_HEADERS }),
  );
}

function configuredSupabasePublicKey(env: NodeJS.ProcessEnv): string | null {
  return (
    env.SUPABASE_PUBLISHABLE_KEY?.trim() ||
    env.VITE_SUPABASE_PUBLISHABLE_KEY?.trim() ||
    env.SUPABASE_ANON_KEY?.trim() ||
    null
  );
}

function configuredPrivateLlmEndpoint(env: NodeJS.ProcessEnv): string | null {
  const raw = env.EVA_LLM_ENDPOINT?.trim() || "http://10.80.0.2:11434";
  let endpoint: URL;
  try {
    endpoint = new URL(raw);
  } catch {
    return null;
  }
  if (
    endpoint.protocol !== "http:" ||
    endpoint.hostname !== "10.80.0.2" ||
    endpoint.port !== "11434"
  ) {
    return null;
  }
  return endpoint.origin;
}

async function readBoundedJson(
  request: Pick<Request, "headers" | "body">,
  maxBytes: number,
): Promise<unknown | null> {
  const contentLength = Number(request.headers.get("content-length") || "0");
  if (!Number.isFinite(contentLength) || contentLength > maxBytes) {
    return null;
  }
  const reader = request.body?.getReader();
  if (!reader) return null;
  const chunks: Uint8Array[] = [];
  let received = 0;
  try {
    while (true) {
      const part = await reader.read();
      if (part.done) break;
      received += part.value.byteLength;
      if (received > maxBytes) return null;
      chunks.push(part.value);
    }
    const combined = new Uint8Array(received);
    let offset = 0;
    for (const chunk of chunks) {
      combined.set(chunk, offset);
      offset += chunk.byteLength;
    }
    return JSON.parse(new TextDecoder().decode(combined));
  } catch {
    return null;
  }
}

async function parseEvaLlmChatBody(
  request: Request,
): Promise<{ empresaId: string; message: string } | null> {
  const body = await readBoundedJson(request, EVA_LLM_MAX_BODY_BYTES);
  if (!body || typeof body !== "object" || Array.isArray(body)) return null;
  const record = body as Record<string, unknown>;
  const empresaId = typeof record.empresaId === "string" ? record.empresaId.trim() : "";
  const message = typeof record.message === "string" ? record.message.trim() : "";
  if (
    !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(empresaId) ||
    message.length < 2 ||
    message.length > EVA_LLM_MAX_MESSAGE_CHARS
  ) {
    return null;
  }
  return { empresaId, message };
}

function reserveEvaLlmRequest(userId: string): boolean {
  const now = Date.now();
  const existing = evaLlmRateWindowByUser.get(userId);
  const window =
    !existing || now - existing.startedAt >= 60_000 ? { startedAt: now, count: 0 } : existing;
  if (window.count >= EVA_LLM_MAX_REQUESTS_PER_MINUTE || evaLlmRequestsInFlight.has(userId))
    return false;
  window.count += 1;
  evaLlmRateWindowByUser.set(userId, window);
  evaLlmRequestsInFlight.add(userId);
  return true;
}

async function evaLlmFetchJson(
  fetchImpl: typeof fetch,
  input: RequestInfo | URL,
  init: RequestInit,
  timeoutMs = EVA_LLM_TIMEOUT_MS,
): Promise<Response> {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    return await fetchImpl(input, { ...init, signal: controller.signal });
  } finally {
    clearTimeout(timer);
  }
}

/**
 * Authenticated same-origin bridge from the EVA server to the private Llama
 * node. It deliberately has no service-role credential, no MCP tools and no
 * external-effect capability. Local answer mode requires an explicit runtime
 * opt-in; shadow evaluation remains a separate, non-customer-facing contract.
 */
export async function createEvaLlmChatResponse(
  request: Request,
  options: EvaLlmChatOptions = {},
): Promise<Response> {
  if (request.method !== "POST") return evaLlmChatError(405, "method_not_allowed");
  const env = options.env ?? process.env;
  if (env.EVA_LLM_CHAT_MODE !== "local") return evaLlmChatError(503, "llm_chat_not_enabled");
  if (env.EXTERNAL_EFFECTS !== "false" || env.EVA_EXTERNAL_EFFECTS !== "false") {
    return evaLlmChatError(503, "external_effects_not_disabled");
  }

  const authorization = request.headers.get("authorization")?.trim() || "";
  const supabaseUrl = env.SUPABASE_URL?.trim().replace(/\/+$/, "");
  const publishableKey = configuredSupabasePublicKey(env);
  const endpoint = configuredPrivateLlmEndpoint(env);
  const body = await parseEvaLlmChatBody(request);
  if (!authorization.startsWith("Bearer ") || !supabaseUrl || !publishableKey || !endpoint) {
    return evaLlmChatError(401, "unauthorized");
  }
  if (!body) return evaLlmChatError(400, "invalid_request");

  const fetchImpl = options.fetchImpl ?? fetch;
  const authHeaders = {
    apikey: publishableKey,
    Authorization: authorization,
    "Content-Type": "application/json",
  };
  try {
    const [userResponse, contextResponse] = await Promise.all([
      evaLlmFetchJson(fetchImpl, `${supabaseUrl}/auth/v1/user`, { headers: authHeaders }, 8_000),
      evaLlmFetchJson(
        fetchImpl,
        `${supabaseUrl}/rest/v1/rpc/eva_my_runtime_context`,
        {
          method: "POST",
          headers: authHeaders,
          body: JSON.stringify({ p_empresa_id: body.empresaId }),
        },
        8_000,
      ),
    ]);
    const user = (await userResponse.json().catch(() => null)) as { id?: unknown } | null;
    const context = (await contextResponse.json().catch(() => null)) as {
      userId?: unknown;
      empresaId?: unknown;
      ownerCLevel?: unknown;
    } | null;
    const userId = typeof user?.id === "string" ? user.id : "";
    if (
      !userResponse.ok ||
      !contextResponse.ok ||
      !userId ||
      context?.userId !== userId ||
      context?.empresaId !== body.empresaId
    ) {
      return evaLlmChatError(401, "unauthorized");
    }
    if (context?.ownerCLevel !== true) {
      return evaLlmChatError(403, "forbidden");
    }

    const crmContextResponse = await evaLlmFetchJson(
      fetchImpl,
      `${supabaseUrl}/rest/v1/rpc/eva_llm_crm_read_context`,
      {
        method: "POST",
        headers: authHeaders,
        body: JSON.stringify({ p_empresa_id: body.empresaId }),
      },
      8_000,
    );
    const crmContext = await readBoundedJson(crmContextResponse, 16_000);
    if (!crmContextResponse.ok || !crmContext || typeof crmContext !== "object") {
      return evaLlmChatError(503, "crm_context_unavailable");
    }

    if (!reserveEvaLlmRequest(userId)) return evaLlmChatError(429, "rate_limited");
    try {
      const llmResponse = await evaLlmFetchJson(fetchImpl, `${endpoint}/api/generate`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          model: "llama3.1:8b",
          system: EVA_LLM_CRM_CONTEXT_INSTRUCTIONS,
          prompt:
            "Contexto CRM verificado:\n" +
            JSON.stringify(crmContext) +
            "\n\nPergunta do usuário:\n" +
            body.message,
          stream: false,
          options: { temperature: 0.2, num_ctx: 4096 },
        }),
      });
      const llmBody = (await readBoundedJson(llmResponse, 64_000)) as { response?: unknown } | null;
      const answer = typeof llmBody?.response === "string" ? llmBody.response.trim() : "";
      if (!llmResponse.ok || !answer || answer.length > 32_000) {
        return evaLlmChatError(502, "llm_unavailable");
      }
      return withSecurityHeaders(
        Response.json(
          { answer, citations: [], provider: "local", externalEffects: false },
          { headers: EVA_LLM_CHAT_HEADERS },
        ),
      );
    } finally {
      evaLlmRequestsInFlight.delete(userId);
    }
  } catch (error) {
    return evaLlmChatError(
      error instanceof DOMException && error.name === "AbortError" ? 504 : 503,
      "llm_unavailable",
    );
  }
}

export async function createPortalSessionResponse(
  request: Request,
  options: PortalSessionOptions = {},
): Promise<Response> {
  const env = options.env ?? process.env;
  // Lápide do plano V2 (V8) e da auditoria (M4): a entrada pelo Portal Yatta já abre o login
  // direto da Eva, sem token. Desligada por padrão até o dono confirmar que nenhum cliente
  // antigo chama esta rota; ligada, responde 410 sem ler corpo nem chamar o Portal.
  if (env.EVA_PORTAL_SESSION_TOMBSTONE_ENABLED === "true") {
    return portalSessionError(410, "function_disabled");
  }
  if (request.method !== "POST") return portalSessionError(405, "method_not_allowed");

  if (portalSessionRateLimited(request, env)) return portalSessionError(429, "too_many_requests");
  const fetchImpl = options.fetchImpl ?? fetch;
  const portalUrl = env.YATTA_PORTAL_INTERNAL_URL?.replace(/\/+$/, "");
  const portalKey = env.CENTRAL_API_KEY?.trim();
  const supabaseUrl = env.SUPABASE_URL?.replace(/\/+$/, "");
  const serviceKey = env.SUPABASE_SERVICE_ROLE_KEY?.trim();
  if (!portalUrl || !portalKey || !supabaseUrl || !serviceKey) {
    return portalSessionError(503, "portal_session_unavailable");
  }

  const contentLength = Number(request.headers.get("content-length") || "0");
  if (contentLength > 8_192) return portalSessionError(413, "payload_too_large");

  const body = (await readBoundedJson(request, 8_192)) as { token?: unknown } | null;
  const token = typeof body?.token === "string" ? body.token.trim() : "";
  if (!token || token.length > 4_096) return portalSessionError(400, "invalid_portal_token");

  try {
    const validationResponse = await fetchImpl(`${portalUrl}/api/sso/validate`, {
      method: "POST",
      cache: "no-store",
      signal: AbortSignal.timeout(PORTAL_SESSION_UPSTREAM_TIMEOUT_MS),
      headers: {
        "Content-Type": "application/json",
        "x-central-api-key": portalKey,
      },
      body: JSON.stringify({ productId: PORTAL_PRODUCT_ID, token }),
    });
    const validation = (await validationResponse.json().catch(() => null)) as {
      productId?: unknown;
      user?: { email?: unknown };
    } | null;
    const email =
      typeof validation?.user?.email === "string" ? validation.user.email.trim().toLowerCase() : "";
    if (!validationResponse.ok || validation?.productId !== PORTAL_PRODUCT_ID || !email) {
      return portalSessionError(401, "invalid_portal_session");
    }

    const linkResponse = await fetchImpl(`${supabaseUrl}/auth/v1/admin/generate_link`, {
      method: "POST",
      cache: "no-store",
      signal: AbortSignal.timeout(PORTAL_SESSION_UPSTREAM_TIMEOUT_MS),
      headers: {
        apikey: serviceKey,
        Authorization: `Bearer ${serviceKey}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({ type: "magiclink", email }),
    });
    const link = (await linkResponse.json().catch(() => null)) as {
      hashed_token?: unknown;
      properties?: { hashed_token?: unknown };
    } | null;
    const tokenHash =
      typeof link?.hashed_token === "string"
        ? link.hashed_token
        : typeof link?.properties?.hashed_token === "string"
          ? link.properties.hashed_token
          : "";
    if (!linkResponse.ok || !tokenHash) return portalSessionError(502, "session_issue_failed");

    return withSecurityHeaders(Response.json({ tokenHash }, { headers: PORTAL_SESSION_HEADERS }));
  } catch {
    return portalSessionError(502, "portal_session_failed");
  }
}

function isFrutoObservabilityRequest(request: Request): boolean {
  const expected = process.env.FRUTO_OBSERVABILITY_KEY?.trim();
  const provided = request.headers.get("x-fruto-observability-key")?.trim();
  if (!expected || !provided) return false;
  const a = Buffer.from(expected);
  const b = Buffer.from(provided);
  return a.length === b.length && timingSafeEqual(a, b);
}

function observabilitySnapshot() {
  return Response.json(
    {
      status: "healthy",
      version: process.env.GIT_SHA?.slice(0, 64) ?? null,
      metrics: { source: "crm-eva", mode: "read_only", eventsAvailable: false },
    },
    { headers: HEALTH_HEADERS },
  );
}

function observabilityEvents(request: Request) {
  const cursor = new URL(request.url).searchParams.get("cursor") ?? "";
  return Response.json({ events: [], nextCursor: cursor }, { headers: HEALTH_HEADERS });
}

let serverEntryPromise: Promise<ServerEntry> | undefined;

async function getServerEntry(): Promise<ServerEntry> {
  if (!serverEntryPromise) {
    serverEntryPromise = import("@tanstack/react-start/server-entry").then(
      (m) => (m.default ?? m) as ServerEntry,
    );
  }
  return serverEntryPromise;
}

// h3 swallows in-handler throws into a normal 500 Response with body
// {"unhandled":true,"message":"HTTPError"} — try/catch alone never fires for those.
async function normalizeCatastrophicSsrResponse(response: Response): Promise<Response> {
  if (response.status < 500) return response;
  const contentType = response.headers.get("content-type") ?? "";
  if (!contentType.includes("application/json")) return response;

  const body = await response.clone().text();
  if (!body.includes('"unhandled":true') || !body.includes('"message":"HTTPError"')) {
    return response;
  }

  console.error(consumeLastCapturedError() ?? new Error("h3 swallowed an SSR HTTPError"));
  return new Response(renderErrorPage(), {
    status: 500,
    headers: { "content-type": "text/html; charset=utf-8" },
  });
}

export function createLivenessResponse(env: NodeJS.ProcessEnv = process.env): Response {
  return withSecurityHeaders(Response.json({ status: "ok" }, { headers: healthHeaders(env) }));
}

/**
 * A deliberately minimal public release proof for the isolated patient host.
 * It does not expose readiness, configuration, tenants, or upstream state.
 */
export function createPatientReleaseResponse(env: NodeJS.ProcessEnv = process.env): Response {
  return withSecurityHeaders(Response.json({ status: "ok" }, { headers: healthHeaders(env) }));
}

/** CRM-side probe of the portal release (server to server, so no browser CORS). */
export const PORTAL_PROBE_PATH = "/api/system-health/portal-release";

/** Server-side cache of the portal probe: 30 s for an answer, 10 s after a failure. */
export const PORTAL_PROBE_CACHE_MS = 30_000;
export const PORTAL_PROBE_FAILURE_CACHE_MS = 10_000;

type PortalProbeResult = { ok: boolean; release: string | null; at: number };
type PortalProbeState = {
  last: PortalProbeResult | null;
  inFlight: Promise<PortalProbeResult> | null;
};
// One state per fetcher (the real fetch in production; each test its own fake).
const portalProbeStates = new WeakMap<typeof fetch, PortalProbeState>();

/**
 * Fetches the fixed `https://<patient host>/releasez` and relays only the
 * status and `x-eva-release`. No caller input reaches the URL; no body, cookie
 * or credential is forwarded either way.
 *
 * Limit (Trem 47, E4): however many screens poll it, the portal gets at most one
 * request per cache window: answers are kept 30 s (failures 10 s) and concurrent
 * callers share the request already in flight.
 */
export async function createPortalProbeResponse(
  fetcher: typeof fetch = fetch,
  env: NodeJS.ProcessEnv = process.env,
  timeoutMs = 3_500,
  now: () => number = Date.now,
): Promise<Response> {
  let state = portalProbeStates.get(fetcher);
  if (!state) {
    state = { last: null, inFlight: null };
    portalProbeStates.set(fetcher, state);
  }
  const last = state.last;
  const fresh =
    last && now() - last.at < (last.ok ? PORTAL_PROBE_CACHE_MS : PORTAL_PROBE_FAILURE_CACHE_MS);
  let result: PortalProbeResult;
  if (fresh && last) {
    result = last;
  } else {
    const current = state;
    current.inFlight ??= probePortalRelease(fetcher, env, timeoutMs, now).then((value) => {
      current.last = value;
      current.inFlight = null;
      return value;
    });
    result = await current.inFlight;
  }
  const headers: Record<string, string> = {
    "cache-control": "no-store",
    "x-eva-probe-cache": fresh ? "hit" : "miss",
  };
  if (result.release) headers["x-eva-release"] = result.release;
  return withSecurityHeaders(
    Response.json(
      { status: result.ok ? "ok" : "error" },
      { status: result.ok ? 200 : 502, headers },
    ),
  );
}

async function probePortalRelease(
  fetcher: typeof fetch,
  env: NodeJS.ProcessEnv,
  timeoutMs: number,
  now: () => number,
): Promise<PortalProbeResult> {
  try {
    const upstream = await fetcher(`https://${configuredPatientHost(env)}${PATIENT_RELEASE_PATH}`, {
      method: "GET",
      cache: "no-store",
      credentials: "omit",
      redirect: "error",
      signal: AbortSignal.timeout(timeoutMs),
    });
    const release = upstream.headers.get("x-eva-release")?.trim().toLowerCase() ?? "";
    return { ok: upstream.ok, release: /^[0-9a-f]{40}$/.test(release) ? release : null, at: now() };
  } catch {
    return { ok: false, release: null, at: now() };
  }
}

function withSecurityHeaders(response: Response): Response {
  const headers = new Headers(response.headers);
  for (const [name, value] of Object.entries(SECURITY_HEADERS)) headers.set(name, value);
  return new Response(response.body, {
    status: response.status,
    statusText: response.statusText,
    headers,
  });
}

function isMcpPath(pathname: string): boolean {
  return (
    pathname === "/mcp" ||
    pathname.startsWith("/mcp/") ||
    pathname === "/.mcp" ||
    pathname.startsWith("/.mcp/") ||
    pathname === "/.well-known/oauth-protected-resource"
  );
}

function getMissingReadinessEnv(env: NodeJS.ProcessEnv): string[] {
  const missing: string[] = [];
  if (!env.SUPABASE_URL?.trim()) missing.push("SUPABASE_URL");
  if (
    !env.SUPABASE_PUBLISHABLE_KEY?.trim() &&
    !env.VITE_SUPABASE_PUBLISHABLE_KEY?.trim() &&
    !env.SUPABASE_ANON_KEY?.trim()
  ) {
    missing.push("SUPABASE_PUBLISHABLE_KEY");
  }
  return missing;
}

async function checkSupabaseReadiness({
  env,
  fetchImpl,
  timeoutMs,
}: Required<ReadinessCheckOptions>): Promise<ReadinessBody["checks"]["supabase"]> {
  const supabaseUrl = env.SUPABASE_URL!.replace(/\/+$/, "");
  const publishableKey =
    env.SUPABASE_PUBLISHABLE_KEY ?? env.VITE_SUPABASE_PUBLISHABLE_KEY ?? env.SUPABASE_ANON_KEY!;
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);

  try {
    const response = await fetchImpl(`${supabaseUrl}/auth/v1/health`, {
      method: "GET",
      headers: {
        Accept: "application/json",
        apikey: publishableKey,
      },
      signal: controller.signal,
    });

    if (!response.ok) {
      return {
        status: "error",
        reason: "upstream_error",
        statusCode: response.status,
      };
    }

    return { status: "ok" };
  } catch (error) {
    if (error instanceof Error && error.name === "AbortError") {
      return { status: "error", reason: "timeout" };
    }

    return { status: "error", reason: "unreachable" };
  } finally {
    clearTimeout(timer);
  }
}

export async function createReadinessResponse(
  options: ReadinessCheckOptions = {},
): Promise<Response> {
  const env = options.env ?? process.env;
  const missing = getMissingReadinessEnv(env);
  const baseBody: Omit<ReadinessBody, "checks"> = { status: "error" };

  if (missing.length > 0) {
    return withSecurityHeaders(
      Response.json(
        {
          ...baseBody,
          checks: {
            config: {
              status: "error",
              missing,
            },
            supabase: {
              status: "error",
              reason: "missing_config",
            },
          },
        } satisfies ReadinessBody,
        {
          status: 503,
          headers: healthHeaders(env),
        },
      ),
    );
  }

  const supabase = await checkSupabaseReadiness({
    env,
    fetchImpl: options.fetchImpl ?? fetch,
    timeoutMs: Math.max(100, options.timeoutMs ?? DEFAULT_READINESS_TIMEOUT_MS),
  });

  if (supabase.status !== "ok") {
    return withSecurityHeaders(
      Response.json(
        {
          ...baseBody,
          checks: {
            config: { status: "ok" },
            supabase,
          },
        } satisfies ReadinessBody,
        {
          status: 503,
          headers: healthHeaders(env),
        },
      ),
    );
  }

  return withSecurityHeaders(
    Response.json(
      {
        status: "ok",
        checks: {
          config: { status: "ok" },
          supabase,
        },
      } satisfies ReadinessBody,
      {
        headers: healthHeaders(env),
      },
    ),
  );
}

export default {
  async fetch(request: Request, env: unknown, ctx: unknown) {
    const url = new URL(request.url);
    const hostRedirect = patientHostRedirect(
      request.headers.get("host"),
      request.method,
      url.pathname,
      url.search,
    );
    if (hostRedirect) {
      return withSecurityHeaders(
        new Response(null, {
          status: hostRedirect.status,
          headers: {
            location: hostRedirect.location,
            "cache-control": hostRedirect.status === 301 ? "public, max-age=86400" : "no-store",
          },
        }),
      );
    }
    if (request.method === "GET") {
      const clinicReturnUrl = patientPortalClinicReturnUrl(
        request.headers.get("host"),
        url.pathname,
        url.search,
      );
      if (clinicReturnUrl) {
        return withSecurityHeaders(
          new Response(CLINIC_RETURN_REDIRECT_BODY, {
            status: 302,
            headers: {
              location: clinicReturnUrl,
              "cache-control": "no-store",
              "content-length": String(Buffer.byteLength(CLINIC_RETURN_REDIRECT_BODY)),
              "content-type": "text/plain; charset=utf-8",
            },
          }),
        );
      }
    }
    // The proxy preserves Host. Do not use url.host here: request URLs can be
    // reconstructed by a runtime and must not silently turn a forged Host
    // header into access to the patient-only surface.
    if (patientHostRequestDecision(request.headers.get("host"), url.pathname) === "deny") {
      return withSecurityHeaders(Response.json({ error: "not_found" }, { status: 404 }));
    }
    if (isPatientWellKnownPath(url.pathname) && isEvaPatientHost(request.headers.get("host"))) {
      return withSecurityHeaders(createPatientWellKnownResponse(request));
    }
    if (url.pathname === "/auth/portal-session") {
      return await createPortalSessionResponse(request);
    }
    if (url.pathname.startsWith("/api/patient-auth/")) {
      return withSecurityHeaders(await createPatientAuthResponse(request));
    }
    if (url.pathname.startsWith(`${PATIENT_MOBILE_PREFIX}/`)) {
      return withSecurityHeaders(await createPatientMobileResponse(request));
    }
    if (url.pathname === PATIENT_PUBLIC_PLANS_API_PATH) {
      return withSecurityHeaders(await createPatientPublicPlansResponse(request));
    }
    if (url.pathname === PATIENT_PUBLIC_PROPOSAL_API_PATH) {
      return withSecurityHeaders(await createPatientPublicProposalResponse(request));
    }
    if (url.pathname === "/api/patient-test-reset") {
      return withSecurityHeaders(await createPatientTestResetResponse(request));
    }
    if (request.method === "GET" && url.pathname === "/healthz") {
      return createLivenessResponse();
    }

    if (
      request.method === "GET" &&
      url.pathname === PORTAL_PROBE_PATH &&
      !isEvaPatientHost(request.headers.get("host"))
    ) {
      return await createPortalProbeResponse();
    }

    if (request.method === "GET" && url.pathname === "/readyz") {
      return await createReadinessResponse();
    }

    if (
      request.method === "GET" &&
      patientHostRequestDecision(request.headers.get("host"), url.pathname) === "allow" &&
      url.pathname === PATIENT_RELEASE_PATH
    ) {
      return createPatientReleaseResponse();
    }

    if (url.pathname === "/api/eva-llm/chat") {
      return await createEvaLlmChatResponse(request);
    }

    if (request.method === "GET" && url.pathname === "/internal/observability/v1/snapshot") {
      return isFrutoObservabilityRequest(request)
        ? observabilitySnapshot()
        : Response.json({ error: "not_found" }, { status: 404 });
    }
    if (request.method === "GET" && url.pathname === "/internal/observability/v1/events") {
      return isFrutoObservabilityRequest(request)
        ? observabilityEvents(request)
        : Response.json({ error: "not_found" }, { status: 404 });
    }

    // The MCP server is authenticated at the protocol layer.  Keep an
    // explicit opt-out for emergency shutdowns, but do not make an omitted
    // environment variable silently turn the authenticated read surface off.
    if (isMcpPath(url.pathname) && process.env.MCP_ENABLED === "false") {
      return withSecurityHeaders(Response.json({ error: "not_found" }, { status: 404 }));
    }

    try {
      const handler = await getServerEntry();
      const response = withSecurityHeaders(
        await normalizeCatastrophicSsrResponse(await handler.fetch(request, env, ctx)),
      );
      // Optional: keep the public patient pages (plans, login) out of search results.
      if (isEvaPatientHost(request.headers.get("host")) && patientPublicPlansNoindex())
        response.headers.set("x-robots-tag", "noindex");
      return response;
    } catch (error) {
      console.error(error);
      return withSecurityHeaders(
        new Response(renderErrorPage(), {
          status: 500,
          headers: { "content-type": "text/html; charset=utf-8" },
        }),
      );
    }
  },
};
