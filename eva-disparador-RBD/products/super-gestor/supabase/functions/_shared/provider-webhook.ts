// Entrada dos avisos automáticos (webhooks) da Paglog, da MobiMedical e da
// assinatura eletrônica (frente L8).
//
// Regras:
// - Sem <PROVEDOR>_MODE definido, o webhook fica desligado e recusa (503).
// - "fake" (cabeçalho fixo x-fake-...: valid) só vale quando ligado de forma
//   explícita E APP_ENV é local/development/test/staging. Em produção, ou sem
//   APP_ENV, "fake" desliga o webhook: nunca aceita o cabeçalho fixo.
// - Modos reais (sandbox/production/live) exigem HMAC-SHA256 do corpo.
//   Se a empresa do evento (organizationId) tiver segredo próprio em
//   integration_connections, só esse segredo vale; senão vale o segredo do
//   ambiente (<PROVEDOR>_WEBHOOK_SECRET). Sem segredo: recusa (fail closed).
// - Respostas sem detalhe interno.
//
// Arquivo sem imports remotos para os testes rodarem sem rede.
import { jsonResponse, requestId } from "./http.ts";
import { verifyHmac } from "./hmac.ts";

export type WebhookProvider = "PAGLOG" | "MOBIMEDICAL" | "SIGNATURE";
export type WebhookMode = "FAKE" | "SIGNED" | "DISABLED";

export type ProviderWebhookConfig = {
  provider: WebhookProvider;
  modeEnv: string;
  secretEnv: string;
  signatureHeader: string;
  fakeHeader: string;
  /** Campo do payload com o id externo do agregado (cobrança, beneficiário, envelope). */
  aggregateFields: string[];
};

export const PAGLOG_WEBHOOK: ProviderWebhookConfig = {
  provider: "PAGLOG",
  modeEnv: "PAGLOG_MODE",
  secretEnv: "PAGLOG_WEBHOOK_SECRET",
  // Nome do cabeçalho e canonicalização devem ser confirmados na documentação oficial da Paglog.
  signatureHeader: "x-paglog-signature",
  fakeHeader: "x-fake-paglog-signature",
  aggregateFields: ["chargeId"],
};

export const MOBIMEDICAL_WEBHOOK: ProviderWebhookConfig = {
  provider: "MOBIMEDICAL",
  modeEnv: "MOBIMEDICAL_MODE",
  secretEnv: "MOBIMEDICAL_WEBHOOK_SECRET",
  signatureHeader: "x-mobimedical-signature",
  fakeHeader: "x-fake-mobimedical-signature",
  aggregateFields: ["beneficiaryId", "externalBeneficiaryId"],
};

export const SIGNATURE_WEBHOOK: ProviderWebhookConfig = {
  provider: "SIGNATURE",
  modeEnv: "SIGNATURE_MODE",
  secretEnv: "SIGNATURE_WEBHOOK_SECRET",
  signatureHeader: "x-signature-provider-signature",
  fakeHeader: "x-fake-signature",
  aggregateFields: ["envelopeId", "externalEnvelopeId"],
};

/** Ambientes em que o modo de mentira pode ser ligado. Qualquer outro conta como produção. */
export const NON_PRODUCTION_ENVIRONMENTS = ["local", "development", "test", "staging"] as const;
const SIGNED_MODES = ["sandbox", "production", "live"];

export const PROVIDER_WEBHOOK_MAX_BODY_BYTES = 256_000;

export type EnvReader = { get(name: string): string | undefined };

export function isNonProductionEnvironment(appEnv: string | undefined): boolean {
  const normalized = appEnv?.trim().toLowerCase() ?? "";
  return (NON_PRODUCTION_ENVIRONMENTS as readonly string[]).includes(normalized);
}

export function resolveWebhookMode(env: EnvReader, config: ProviderWebhookConfig): WebhookMode {
  const mode = env.get(config.modeEnv)?.trim().toLowerCase() ?? "";
  if (mode === "fake") {
    return isNonProductionEnvironment(env.get("APP_ENV")) ? "FAKE" : "DISABLED";
  }
  if (SIGNED_MODES.includes(mode)) return "SIGNED";
  // Vazio, "disabled", "off" ou valor desconhecido: desligado.
  return "DISABLED";
}

const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export function isUuid(value: unknown): value is string {
  return typeof value === "string" && UUID_PATTERN.test(value);
}

function boundedText(value: unknown, max = 200): string | undefined {
  return typeof value === "string" && value.length > 0 && value.length <= max ? value : undefined;
}

export type ProviderWebhookEvent = {
  id: string;
  type: string;
  organizationId?: string;
  aggregateExternalId?: string;
  occurredAt?: string;
  payload: Record<string, unknown>;
};

/** Lê o evento do corpo; null quando não tem o mínimo (id, type, organizationId válido se vier). */
export function parseProviderWebhookEvent(
  config: ProviderWebhookConfig,
  raw: unknown,
): ProviderWebhookEvent | null {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return null;
  const payload = raw as Record<string, unknown>;
  const id = boundedText(payload.id);
  const type = boundedText(payload.type, 100);
  if (!id || !type) return null;
  if (payload.organizationId !== undefined && payload.organizationId !== null) {
    if (!isUuid(payload.organizationId)) return null;
  }
  const aggregate = config.aggregateFields
    .map((field) => boundedText(payload[field]))
    .find((value) => value !== undefined);
  return {
    id,
    type,
    organizationId: isUuid(payload.organizationId) ? payload.organizationId : undefined,
    aggregateExternalId: aggregate,
    occurredAt: boundedText(payload.occurredAt, 64),
    payload,
  };
}

export type ProviderWebhookDependencies = {
  env: EnvReader;
  /**
   * Segredo próprio da empresa para este provedor (integration_connections).
   * null quando a empresa não tem segredo cadastrado. Deve lançar erro quando
   * existir mas não puder ser lido (o webhook então recusa).
   */
  organizationSecret: (organizationId: string, provider: WebhookProvider) => Promise<string | null>;
  persist: (input: {
    organizationId?: string;
    provider: WebhookProvider;
    eventId: string;
    eventType: string;
    aggregateExternalId?: string;
    occurredAt?: string;
    payload: Record<string, unknown>;
    headers: Record<string, string>;
  }) => Promise<{ duplicate: boolean }>;
};

export type ProviderWebhookAuthentication =
  | { ok: true; via: "FAKE" | "ORGANIZATION_SECRET" | "ENVIRONMENT_SECRET" }
  | { ok: false; reason: "DISABLED" | "NOT_CONFIGURED" | "UNAUTHENTICATED" };

export async function authenticateProviderWebhook(input: {
  config: ProviderWebhookConfig;
  dependencies: ProviderWebhookDependencies;
  headers: Headers;
  body: Uint8Array;
  organizationId?: string;
}): Promise<ProviderWebhookAuthentication> {
  const { config, dependencies } = input;
  const mode = resolveWebhookMode(dependencies.env, config);
  if (mode === "DISABLED") return { ok: false, reason: "DISABLED" };

  if (mode === "FAKE") {
    return input.headers.get(config.fakeHeader) === "valid"
      ? { ok: true, via: "FAKE" }
      : { ok: false, reason: "UNAUTHENTICATED" };
  }

  const signature = input.headers.get(config.signatureHeader);
  if (!signature) return { ok: false, reason: "UNAUTHENTICATED" };

  if (input.organizationId) {
    const organizationSecret = await dependencies.organizationSecret(
      input.organizationId,
      config.provider,
    );
    if (organizationSecret) {
      return (await hmacMatches(organizationSecret, input.body, signature))
        ? { ok: true, via: "ORGANIZATION_SECRET" }
        : { ok: false, reason: "UNAUTHENTICATED" };
    }
  }

  const environmentSecret = dependencies.env.get(config.secretEnv);
  if (!environmentSecret) return { ok: false, reason: "NOT_CONFIGURED" };
  return (await hmacMatches(environmentSecret, input.body, signature))
    ? { ok: true, via: "ENVIRONMENT_SECRET" }
    : { ok: false, reason: "UNAUTHENTICATED" };
}

async function hmacMatches(secret: string, body: Uint8Array, signature: string): Promise<boolean> {
  try {
    await verifyHmac({ secret, body, signature: signature.trim().toLowerCase() });
    return true;
  } catch {
    return false;
  }
}

const noStore = { "cache-control": "no-store" };

export function createProviderWebhookHandler(
  config: ProviderWebhookConfig,
  dependencies: ProviderWebhookDependencies,
) {
  return async (request: Request): Promise<Response> => {
    const id = requestId(request);
    if (request.method === "OPTIONS") return jsonResponse({}, 204);
    if (request.method !== "POST") return jsonResponse({ error: "method_not_allowed" }, 405);

    try {
      // Desligado: recusa antes de ler o corpo.
      if (resolveWebhookMode(dependencies.env, config) === "DISABLED") {
        return jsonResponse({ error: "webhook_unavailable", requestId: id }, 503, noStore);
      }

      const declaredLength = Number(request.headers.get("content-length") ?? "0");
      if (declaredLength > PROVIDER_WEBHOOK_MAX_BODY_BYTES) {
        return jsonResponse({ error: "payload_too_large", requestId: id }, 413, noStore);
      }
      const body = new Uint8Array(await request.arrayBuffer());
      if (body.byteLength > PROVIDER_WEBHOOK_MAX_BODY_BYTES) {
        return jsonResponse({ error: "payload_too_large", requestId: id }, 413, noStore);
      }

      let raw: unknown;
      try {
        raw = JSON.parse(new TextDecoder().decode(body));
      } catch {
        raw = null;
      }
      // A empresa declarada só serve para escolher o segredo; o evento só é
      // gravado depois de autenticado.
      const declaredOrganization =
        raw && typeof raw === "object" && isUuid((raw as Record<string, unknown>).organizationId)
          ? ((raw as Record<string, unknown>).organizationId as string)
          : undefined;

      const authentication = await authenticateProviderWebhook({
        config,
        dependencies,
        headers: request.headers,
        body,
        organizationId: declaredOrganization,
      });
      if (!authentication.ok) {
        return authentication.reason === "UNAUTHENTICATED"
          ? jsonResponse({ error: "invalid_webhook_auth", requestId: id }, 401, noStore)
          : jsonResponse({ error: "webhook_unavailable", requestId: id }, 503, noStore);
      }

      const event = parseProviderWebhookEvent(config, raw);
      if (!event) return jsonResponse({ error: "invalid_event", requestId: id }, 422, noStore);

      const persisted = await dependencies.persist({
        organizationId: event.organizationId,
        provider: config.provider,
        eventId: event.id,
        eventType: event.type,
        aggregateExternalId: event.aggregateExternalId,
        occurredAt: event.occurredAt,
        payload: event.payload,
        headers: { "x-request-id": id },
      });

      return jsonResponse(
        { accepted: true, duplicate: persisted.duplicate, requestId: id },
        persisted.duplicate ? 200 : 202,
        noStore,
      );
    } catch {
      // Falha de configuração ou do banco: sem detalhes na resposta.
      return jsonResponse({ error: "webhook_unavailable", requestId: id }, 503, noStore);
    }
  };
}
