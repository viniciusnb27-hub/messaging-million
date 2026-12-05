import { timingSafeEqualText } from "./hash.ts";
import {
  createClient,
  type SupabaseClient,
  type User,
} from "https://esm.sh/@supabase/supabase-js@2.49.4";
import { z } from "https://esm.sh/zod@4.4.3";
import {
  browserOriginAllowList,
  createInternalSecretCache,
  isAllowedBrowserOrigin,
  safeError,
  sanitizeLogContext,
} from "./request-security-core.ts";
import { PATIENT_ORIGIN_ENV } from "./patient-origin.ts";
import { failureReason, functionNameFromRequest, logFailure } from "./failure-log.ts";

const MAX_JSON_BYTES = 1_048_576;

export class HttpError extends Error {
  constructor(
    public readonly status: number,
    public readonly code: string,
    message: string,
  ) {
    super(message);
  }
}

function env(name: string): string {
  const value = Deno.env.get(name)?.trim();
  if (!value) throw new HttpError(500, "missing_configuration", `Missing ${name} configuration.`);
  return value;
}

function allowedOrigins(): string {
  return browserOriginAllowList(
    Deno.env.get("EVA_ALLOWED_ORIGINS"),
    Deno.env.get(PATIENT_ORIGIN_ENV),
  );
}

export function corsHeaders(request: Request): HeadersInit {
  const origin = request.headers.get("origin");
  const headers: Record<string, string> = {
    "Access-Control-Allow-Headers":
      "authorization, x-client-info, apikey, content-type, x-eva-portal-session, x-eva-internal-secret, x-eva-signature, x-eva-timestamp, x-eva-device-id, x-eva-webhook-token, x-eva-mcp-actor-id",
    "Access-Control-Allow-Methods": "POST, OPTIONS",
    Vary: "Origin",
  };

  if (isAllowedBrowserOrigin(origin, allowedOrigins())) {
    headers["Access-Control-Allow-Origin"] = origin!;
  }

  return headers;
}

export function handlePreflight(request: Request): Response | null {
  if (request.method !== "OPTIONS") return null;
  if (!isAllowedBrowserOrigin(request.headers.get("origin"), allowedOrigins())) {
    return new Response(null, { status: 403, headers: corsHeaders(request) });
  }
  return new Response(null, { status: 204, headers: corsHeaders(request) });
}

export function jsonResponse(request: Request, status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders(request), "Content-Type": "application/json; charset=utf-8" },
  });
}

export function errorResponse(request: Request, error: unknown): Response {
  const publicError = safeError(error);
  const status = error instanceof HttpError ? error.status : 500;
  // Record only the stable, public error classification. This makes an
  // authenticated production denial diagnosable without ever logging request
  // bodies, authorization headers, session material, or personal data.
  logEvent(status >= 500 ? "function_error" : "function_rejected", {
    status,
    error_code: publicError.code,
    error_type: error instanceof Error ? error.name : typeof error,
  });
  // The public body hides 5xx codes ("internal_error"); the log keeps the real
  // one (HttpError.code, Postgres/PostgREST code or our snake_case message) so
  // a 503 is never "internal_error" with no reason in the function log.
  logFailure({
    fn: functionNameFromRequest(request),
    event: status >= 500 ? "edge_function_error" : "edge_function_rejected",
    reason:
      error instanceof HttpError
        ? error.code
        : failureReason(error, status >= 500 ? "unhandled_exception" : publicError.code),
    status,
    context: { error_type: error instanceof Error ? error.name : typeof error },
  });
  return jsonResponse(request, status, { error: publicError });
}

export async function readValidatedJson<T>(request: Request, schema: z.ZodType<T>): Promise<T> {
  const contentLength = Number(request.headers.get("content-length") ?? 0);
  if (contentLength > MAX_JSON_BYTES) {
    throw new HttpError(413, "payload_too_large", "Payload excede o limite permitido.");
  }

  const raw = await request.text();
  if (new TextEncoder().encode(raw).byteLength > MAX_JSON_BYTES) {
    throw new HttpError(413, "payload_too_large", "Payload excede o limite permitido.");
  }

  let parsed: unknown;
  try {
    parsed = raw ? JSON.parse(raw) : {};
  } catch {
    throw new HttpError(400, "invalid_json", "JSON inválido.");
  }

  const result = schema.safeParse(parsed);
  if (!result.success) {
    throw new HttpError(400, "invalid_payload", "Payload inválido.");
  }
  return result.data;
}

export async function readLimitedText(
  request: Request,
  maxBytes = MAX_JSON_BYTES,
): Promise<string> {
  const contentLength = Number(request.headers.get("content-length") ?? 0);
  if (contentLength > maxBytes) {
    throw new HttpError(413, "payload_too_large", "Payload excede o limite permitido.");
  }
  const raw = await request.text();
  if (new TextEncoder().encode(raw).byteLength > maxBytes) {
    throw new HttpError(413, "payload_too_large", "Payload excede o limite permitido.");
  }
  return raw;
}

export function createServiceClient(): SupabaseClient {
  return createClient(env("SUPABASE_URL"), env("SUPABASE_SERVICE_ROLE_KEY"));
}

function readPortalSessionGrant(request: Request): string | null {
  if (!request.headers.has("x-eva-portal-session")) return null;
  const portalGrant = request.headers.get("x-eva-portal-session")?.trim() ?? "";
  if (portalGrant && /^[A-Za-z0-9_-]{43}$/.test(portalGrant)) return portalGrant;
  throw new HttpError(
    403,
    "portal_auth_required",
    "Entre novamente pelo Portal Yatta para continuar.",
  );
}

export function createUserClient(request: Request): SupabaseClient {
  const authorization = request.headers.get("authorization");
  if (!authorization?.startsWith("Bearer ")) {
    throw new HttpError(401, "unauthorized", "Autenticação obrigatória.");
  }
  const portalGrant = readPortalSessionGrant(request);
  const headers: Record<string, string> = { Authorization: authorization };
  if (portalGrant) headers["x-eva-portal-session"] = portalGrant;
  const patientProof = request.headers.get("x-eva-patient-proof");
  if (patientProof !== null && !/^[0-9a-f]{64}$/.test(patientProof))
    throw new HttpError(403, "patient_auth_required", "Desbloqueie seu acesso para continuar.");
  if (patientProof && /^[0-9a-f]{64}$/.test(patientProof))
    headers["x-eva-patient-proof"] = patientProof;
  return createClient(env("SUPABASE_URL"), env("SUPABASE_ANON_KEY"), {
    global: { headers },
  });
}

export async function requireUser(request: Request): Promise<User> {
  const authorization = request.headers.get("authorization");
  if (!authorization?.startsWith("Bearer ")) {
    throw new HttpError(401, "unauthorized", "Autenticação obrigatória.");
  }

  const client = createUserClient(request);
  const { data, error } = await client.auth.getUser();
  if (error || !data.user) {
    throw new HttpError(401, "unauthorized", "Autenticação inválida.");
  }

  const { data: portalSession, error: portalError } = await client.rpc(
    "eva_assert_portal_session_if_enforced",
  );
  // Scalar RPC results can reach the Edge runtime either as JSON booleans or
  // their string representation, depending on the PostgREST client path.
  if (portalError || (portalSession !== true && portalSession !== "true")) {
    throw new HttpError(
      403,
      "portal_auth_required",
      "Entre novamente pelo Portal Yatta para continuar.",
    );
  }

  const { data: activeProfile, error: profileError } = await client.rpc(
    "eva_assert_active_profile",
  );
  if (profileError || (activeProfile !== true && activeProfile !== "true")) {
    throw new HttpError(
      403,
      "profile_inactive",
      "Seu acesso à EVA está inativo. Solicite a reativação no Portal Yatta.",
    );
  }
  const { data: patientAllowed, error: patientError } = await client.rpc(
    "eva_patient_auth_session_gate",
  );
  if (patientError || patientAllowed !== true) {
    throw new HttpError(403, "patient_auth_required", "Desbloqueie seu acesso para continuar.");
  }
  return data.user;
}

// Platform-wide provider views (every WhatsApp instance of every franchise)
// are for the Super Admin only. requireUser runs the portal, active-profile
// and patient-session checks first.
export async function requirePlatformAdmin(request: Request): Promise<User> {
  const user = await requireUser(request);
  const { data, error } = await createUserClient(request)
    .from("user_roles")
    .select("role")
    .eq("user_id", user.id);
  if (error) {
    throw new HttpError(503, "role_lookup_failed", "Não foi possível validar o acesso.");
  }
  if (!(data ?? []).some((row: { role?: unknown }) => row.role === "admin")) {
    throw new HttpError(403, "forbidden", "Acesso permitido somente para Super Admin.");
  }
  return user;
}

/**
 * A EVA tem dois vocabulários de capacidade:
 *  - legado, com dois-pontos ("devices:manage", "settings:view"), devolvido por
 *    public.eva_my_operations() a partir do papel em crm_empresa_members;
 *  - V11, com ponto ("integrations.read", "integrations.salvy.manage"),
 *    devolvido por public.eva_my_runtime_context(empresa) a partir de
 *    private.eva_effective_capabilities — a mesma autoridade que as RPCs usam
 *    em private.eva_has_capability.
 * Cada nome é conferido na fonte do seu vocabulário. Antes, nomes V11 eram
 * procurados em eva_my_operations e davam 403 até para o dono.
 */
export const LEGACY_EMPRESA_CAPABILITIES = [
  "dashboard:view",
  "workspace:seller",
  "workspace:supervisor",
  "crm:view",
  "inbox:view",
  "erp:view",
  "finance:view",
  "devices:manage",
  "agents:manage",
  "disparos:manage",
  "campaigns:manage",
  "reports:view",
  "reports:manage",
  "settings:view",
  "users:manage",
  "academy:launch",
  "clinic:launch",
  "cofre:view",
  "operations:select",
] as const;

export function isLegacyEmpresaCapability(capability: string): boolean {
  return capability.includes(":");
}

export async function requireEmpresaCapability(
  request: Request,
  empresaId: string,
  capability: string,
): Promise<void> {
  const client = createUserClient(request);

  if (!isLegacyEmpresaCapability(capability)) {
    const { data, error } = await client.rpc("eva_my_runtime_context", {
      p_empresa_id: empresaId,
    });
    if (error && (error as { code?: string }).code === "42501") {
      throw new HttpError(403, "forbidden", "Operação não autorizada para esta empresa.");
    }
    if (error || !data || typeof data !== "object") {
      throw new HttpError(
        503,
        "operation_authorization_unavailable",
        "Não foi possível validar a operação selecionada.",
      );
    }
    const runtime = data as { empresaId?: unknown; capabilities?: unknown };
    const capabilities = Array.isArray(runtime.capabilities) ? runtime.capabilities : [];
    if (
      runtime.empresaId !== empresaId ||
      !(capabilities.includes("*") || capabilities.includes(capability))
    ) {
      throw new HttpError(403, "forbidden", "Operação não autorizada para esta empresa.");
    }
    return;
  }

  const { data, error } = await client.rpc("eva_my_operations");
  if (error) {
    throw new HttpError(
      503,
      "operation_authorization_unavailable",
      "Não foi possível validar a operação selecionada.",
    );
  }

  const operation = Array.isArray(data) ? data.find((row) => row?.empresa_id === empresaId) : null;
  const capabilities = Array.isArray(operation?.capabilities) ? operation.capabilities : [];
  if (!operation || !capabilities.includes(capability)) {
    throw new HttpError(403, "forbidden", "Operação não autorizada para esta empresa.");
  }
}

export function requirePost(request: Request): void {
  if (request.method !== "POST") {
    throw new HttpError(405, "method_not_allowed", "Método não permitido.");
  }
}

export async function consumeUserRateLimit(
  client: SupabaseClient,
  userId: string,
  scope: string,
  limit: number,
  windowSeconds: number,
): Promise<void> {
  const { data, error } = await client.rpc("consume_public_simulator_rate_limit", {
    p_rate_key: `authenticated:${scope}:${userId}`,
    p_limit: limit,
    p_window_seconds: windowSeconds,
  });

  if (error) {
    throw new HttpError(500, "rate_limit_failed", "Falha ao proteger esta operação.");
  }
  if (data !== true) {
    throw new HttpError(
      429,
      "rate_limited",
      "Limite temporário atingido. Tente novamente em instantes.",
    );
  }
}

export async function getBlockedProviderInstanceNames(
  client: SupabaseClient,
  provider: "evolution" | "uazapi",
  empresaId: string,
): Promise<Set<string>> {
  const { data, error } = await client
    .from("device_empresa_assignments")
    .select("empresa_id, devices!inner(provider, instance_name)")
    .is("released_at", null)
    .eq("devices.provider", provider);
  if (error) {
    throw new HttpError(
      500,
      "device_assignment_lookup_failed",
      "Não foi possível validar as instâncias desta empresa.",
    );
  }

  const ownersByInstance = new Map<string, Set<string>>();
  for (const row of data ?? []) {
    const record = row as {
      empresa_id?: unknown;
      devices?: { instance_name?: unknown } | Array<{ instance_name?: unknown }> | null;
    };
    const device = Array.isArray(record.devices) ? record.devices[0] : record.devices;
    const instanceName =
      typeof device?.instance_name === "string" ? device.instance_name.trim() : "";
    if (!instanceName || typeof record.empresa_id !== "string") continue;
    const owners = ownersByInstance.get(instanceName) ?? new Set<string>();
    owners.add(record.empresa_id);
    ownersByInstance.set(instanceName, owners);
  }

  return new Set(
    [...ownersByInstance.entries()]
      .filter(([, owners]) => [...owners].some((owner) => owner !== empresaId))
      .map(([instanceName]) => instanceName),
  );
}

export async function fetchWithTimeout(
  input: RequestInfo | URL,
  init: RequestInit,
  timeoutMs: number,
): Promise<Response> {
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), timeoutMs);
  try {
    return await fetch(input, { ...init, signal: controller.signal });
  } catch (error) {
    if (error instanceof DOMException && error.name === "AbortError") {
      throw new HttpError(504, "upstream_timeout", "O provedor excedeu o tempo de resposta.");
    }
    throw error;
  } finally {
    clearTimeout(timeout);
  }
}

export async function requireDeviceEmpresaAccess(
  request: Request,
  deviceId: string,
): Promise<{ empresaId: string }> {
  const client = createUserClient(request);
  const { data, error } = await client
    .from("device_empresa_assignments")
    .select("empresa_id")
    .eq("device_id", deviceId)
    .is("released_at", null)
    .maybeSingle();
  if (error) {
    throw new HttpError(
      503,
      "device_authorization_unavailable",
      "Não foi possível validar o acesso ao dispositivo.",
    );
  }
  if (!data || typeof data.empresa_id !== "string") {
    throw new HttpError(403, "forbidden", "Você não pode acessar este dispositivo.");
  }
  return { empresaId: data.empresa_id };
}

export async function requireOwnedRecord(
  client: SupabaseClient,
  table: "devices" | "agents" | "blast_campaigns" | "conversations",
  id: string,
  userId: string,
): Promise<void> {
  const { data, error } = await client.from(table).select("id, user_id").eq("id", id).maybeSingle();
  if (error) throw new HttpError(500, "record_lookup_failed", "Falha ao validar o recurso.");
  if (!data) throw new HttpError(404, "not_found", "Recurso não encontrado.");
  if (data.user_id !== userId)
    throw new HttpError(403, "forbidden", "Você não pode acessar este recurso.");
}

export async function getAgentLlmCredential(
  client: SupabaseClient,
  agentId: string,
): Promise<string | null> {
  const { data, error } = await client
    .rpc("get_agent_credentials_for_service", { p_agent_id: agentId })
    .maybeSingle();
  if (error)
    throw new HttpError(
      500,
      "credential_lookup_failed",
      "Falha ao carregar a credencial do agente.",
    );
  const credential = data as { llm_api_key?: string | null } | null;
  return credential?.llm_api_key ?? null;
}

export async function getDeviceCredentials(
  client: SupabaseClient,
  deviceId: string,
): Promise<{
  api_url: string | null;
  api_token: string | null;
  admin_token: string | null;
  instance_token: string | null;
}> {
  const { data, error } = await client
    .rpc("get_device_credentials_for_service", { p_device_id: deviceId })
    .maybeSingle();
  if (error) {
    throw new HttpError(
      500,
      "credential_lookup_failed",
      "Falha ao carregar a credencial do dispositivo.",
    );
  }
  if (!data) {
    throw new HttpError(
      409,
      "missing_credentials",
      "A credencial do dispositivo não está configurada.",
    );
  }
  return data as {
    api_url: string | null;
    api_token: string | null;
    admin_token: string | null;
    instance_token: string | null;
  };
}

export async function consumePublicSimulatorRateLimit(
  client: SupabaseClient,
  _request: Request,
  shareId: string,
  scope: "agent" | "chat",
): Promise<void> {
  const limit = scope === "chat" ? 12 : 30;
  const rateKey = `public-simulator:${scope}:${shareId}`;
  const { data, error } = await client.rpc("consume_public_simulator_rate_limit", {
    p_rate_key: rateKey,
    p_limit: limit,
    p_window_seconds: 60,
  });
  if (error)
    throw new HttpError(500, "rate_limit_failed", "Falha ao proteger o simulador público.");
  if (data !== true) throw new HttpError(429, "rate_limited", "Tente novamente em instantes.");
}

export async function secureEqual(left: string, right: string): Promise<boolean> {
  return timingSafeEqualText(left, right);
}

const internalSecretCache = createInternalSecretCache();

export async function requireInternalRequest(request: Request): Promise<void> {
  const provided = request.headers.get("x-eva-internal-secret");
  if (!provided || provided.length < 32 || provided.length > 256) {
    throw new HttpError(401, "unauthorized_internal_request", "Credencial interna inválida.");
  }
  // Só o resultado positivo é cacheado (60 s): banco degradado não derruba todos os workers.
  if (internalSecretCache.isValid(provided)) return;
  const service = createServiceClient();
  const { data: valid, error } = await service.rpc("verify_internal_request_secret_for_service", {
    p_secret: provided,
  });
  if (error) {
    throw new HttpError(
      503,
      "internal_authentication_unavailable",
      "Autenticação interna indisponível.",
    );
  }
  if (valid !== true) {
    throw new HttpError(401, "unauthorized_internal_request", "Credencial interna inválida.");
  }
  internalSecretCache.remember(provided);
}

export async function requireInternalOrServiceRoleRequest(request: Request): Promise<void> {
  const schedulerSecret = request.headers.get("x-eva-scheduler-secret")?.trim();
  const runtimeSchedulerSecret = Deno.env.get("EVA_SCHEDULER_SHARED_SECRET")?.trim();
  if (
    schedulerSecret &&
    runtimeSchedulerSecret &&
    (await secureEqual(schedulerSecret, runtimeSchedulerSecret))
  ) {
    return;
  }

  const providedInternalSecret = request.headers.get("x-eva-internal-secret");
  if (providedInternalSecret) {
    await requireInternalRequest(request);
    return;
  }

  const authorization = request.headers.get("authorization");
  const bearerToken = authorization?.match(/^Bearer\s+(.+)$/i)?.[1]?.trim();
  const apiKeyToken = request.headers.get("apikey")?.trim();
  for (const providedToken of [bearerToken, apiKeyToken]) {
    if (!providedToken) continue;
    for (const credential of runtimeServiceCredentials()) {
      if (await secureEqual(providedToken, credential)) return;
    }
  }

  throw new HttpError(401, "unauthorized_internal_request", "Credencial interna inválida.");
}

export function runtimeServiceCredentials(): string[] {
  const credentials = [Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")?.trim()].filter(
    (value): value is string => Boolean(value),
  );
  const serializedSecretKeys = Deno.env.get("SUPABASE_SECRET_KEYS")?.trim();
  if (!serializedSecretKeys) return credentials;
  try {
    const parsed = JSON.parse(serializedSecretKeys) as Record<string, unknown>;
    for (const value of Object.values(parsed)) {
      if (typeof value === "string" && value.trim()) credentials.push(value.trim());
    }
  } catch {
    // The legacy credential remains available when new-key configuration is malformed.
  }
  return [...new Set(credentials)];
}

export async function requireGatewayVerifiedServiceRoleToken(request: Request): Promise<string> {
  const authorization = request.headers.get("authorization");
  const bearerToken = authorization?.match(/^Bearer\s+(.+)$/i)?.[1]?.trim() ?? null;
  const runtimeServiceRoleToken = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")?.trim();
  if (
    !bearerToken ||
    !runtimeServiceRoleToken ||
    !(await secureEqual(bearerToken, runtimeServiceRoleToken))
  ) {
    throw new HttpError(401, "unauthorized_internal_request", "Invalid internal credential.");
  }
  return bearerToken;
}

export async function requireProviderWebhookAuthentication(
  request: Request,
  service: SupabaseClient,
  provider: "evolution" | "uazapi",
): Promise<string> {
  if (request.method !== "POST") {
    throw new HttpError(405, "method_not_allowed", "Método não permitido.");
  }

  const url = new URL(request.url);
  const deviceId = request.headers.get("x-eva-device-id") ?? url.searchParams.get("device_id");
  const token = request.headers.get("x-eva-webhook-token") ?? url.searchParams.get("token");
  if (
    !deviceId ||
    !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(deviceId) ||
    !token ||
    token.length < 32 ||
    token.length > 256
  ) {
    throw new HttpError(401, "invalid_webhook", "Webhook não autenticado.");
  }

  const { data: valid, error } = await service.rpc("verify_provider_webhook_auth_for_service", {
    p_device_id: deviceId,
    p_provider: provider,
    p_token: token,
  });
  if (error) {
    logEvent("webhook_auth_verification_failed", {
      provider,
      device_id: deviceId,
      error_type: "database_error",
    });
    logFailure({
      fn: functionNameFromRequest(request),
      event: "webhook_auth_verification_failed",
      reason: failureReason(error, "database_error"),
      status: 503,
      context: { provider },
    });
    throw new HttpError(503, "webhook_auth_unavailable", "Validação temporariamente indisponível.");
  }
  if (!valid) throw new HttpError(401, "invalid_webhook", "Webhook não autenticado.");
  return deviceId;
}

export function logEvent(event: string, context: Record<string, unknown> = {}): void {
  console.log(JSON.stringify({ event, ...sanitizeLogContext(context) }));
}

export { z };
