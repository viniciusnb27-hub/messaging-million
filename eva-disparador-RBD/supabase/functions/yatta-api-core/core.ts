// Base da Yatta API: /me, destinos de webhook, eventos e uso (common.yaml).
//
// Esta camada só autentica, recorta e valida. O recorte pelo parceiro e pelo ambiente fica no
// banco, a partir da credencial do token. O token só existe aqui em memória: o banco recebe o hash.
// A entrega de webhook (rota interna) tem flag e segredo próprios e nasce desligada.

import { readBodyLimited, sha256Hex } from "../yatta-api-token/core.ts";
import type { ApiEnvironment, IntrospectResult } from "../yatta-api-mobimedical/core.ts";
import { checkWebhookUrl, type DispatchSummary } from "./delivery.ts";

export type { ApiEnvironment, IntrospectResult };

const MAX_BODY_BYTES = 16_384;
const DEFAULT_LIMIT = 50;
const MAX_LIMIT = 200;
const MAX_EVENTS = 50;
const DISPATCH_BATCH = 20;
const TOKEN_PATTERN = /^yat_at_[0-9a-f]{64}$/;
const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const IDEMPOTENCY_PATTERN = /^[A-Za-z0-9._:-]{16,200}$/;
const EVENT_TYPE_PATTERN = /^[a-z][a-z0-9_]*(\.[a-z][a-z0-9_]*)+$/;
const PERIOD_PATTERN = /^\d{4}-(0[1-9]|1[0-2])$/;

const SCOPE_WEBHOOKS = "webhooks.manage";
const SCOPE_EVENTS = "events.read";
const SCOPE_USAGE = "usage.read";

/** Recorte da credencial. Vem sempre do token, nunca da requisição. */
export type CredentialScope = { apiClientId: string; empresaId: string };

export type EndpointRow = {
  id: string;
  url: string;
  events: string[];
  enabled: boolean;
  createdAt: string;
  secret?: string;
};

export type EventRow = {
  id: string;
  type: string;
  createdAt: string;
  apiVersion: string;
  accountId?: string | null;
  data: Record<string, unknown>;
};

export type Refusal = {
  error:
    | "client_not_found"
    | "endpoint_not_found"
    | "event_not_found"
    | "idempotency_conflict"
    | "endpoint_limit"
    | "events_invalid"
    | "url_invalid";
};

export type Page<T> = { data: T[]; page: { hasMore: boolean; nextCursor: string | null } };
export type Result<T> = { result: T; replayed?: boolean } | Refusal;
export type Queued = { eventId: string; queued: number };
export type WriteKey = { idempotencyKey: string; requestHash: string };

export type CoreStore = {
  me: (
    scope: CredentialScope,
  ) => Promise<{ clientId: string; partnerName: string; environment: ApiEnvironment } | Refusal>;
  listEndpoints: (
    scope: CredentialScope,
    input: { limit: number; cursor: string | null },
  ) => Promise<Page<EndpointRow> | Refusal>;
  getEndpoint: (scope: CredentialScope, endpointId: string) => Promise<Result<EndpointRow>>;
  createEndpoint: (
    scope: CredentialScope,
    input: WriteKey & { url: string; events: string[] },
  ) => Promise<Result<EndpointRow>>;
  updateEndpoint: (
    scope: CredentialScope,
    input: WriteKey & {
      endpointId: string;
      url: string | null;
      events: string[] | null;
      enabled: boolean | null;
    },
  ) => Promise<Result<EndpointRow>>;
  deleteEndpoint: (
    scope: CredentialScope,
    endpointId: string,
  ) => Promise<{ deleted: true } | Refusal>;
  rotateSecret: (
    scope: CredentialScope,
    input: WriteKey & { endpointId: string },
  ) => Promise<Result<EndpointRow>>;
  testEndpoint: (
    scope: CredentialScope,
    input: WriteKey & { endpointId: string },
  ) => Promise<Result<Queued>>;
  listEvents: (
    scope: CredentialScope,
    input: { limit: number; cursor: string | null; type: string | null },
  ) => Promise<Page<EventRow> | Refusal>;
  redeliverEvent: (
    scope: CredentialScope,
    input: WriteKey & { eventId: string },
  ) => Promise<Result<Queued>>;
  usage: (
    scope: CredentialScope,
    period: string,
  ) => Promise<
    { period: string; metrics: { product: string; metric: string; quantity: number }[] } | Refusal
  >;
};

export type CoreDeps = {
  enabled: boolean;
  environment: ApiEnvironment;
  introspect: (tokenHash: string) => Promise<IntrospectResult>;
  store: CoreStore;
  allow: (key: string) => boolean;
  log: (event: Record<string, unknown>) => void;
  /** Entrega de webhook: desligada até o dono pedir. */
  delivery: {
    enabled: boolean;
    secret: string | null;
    dispatch: (limit: number) => Promise<DispatchSummary>;
  };
};

type FieldError = { field: string; message: string };

type Route =
  | { op: "me"; scope: null }
  | { op: "listEndpoints"; scope: string }
  | { op: "createEndpoint"; scope: string }
  | { op: "getEndpoint"; scope: string; id: string }
  | { op: "updateEndpoint"; scope: string; id: string }
  | { op: "deleteEndpoint"; scope: string; id: string }
  | { op: "rotateSecret"; scope: string; id: string }
  | { op: "testEndpoint"; scope: string; id: string }
  | { op: "listEvents"; scope: string }
  | { op: "redeliverEvent"; scope: string; id: string }
  | { op: "usage"; scope: string };

type RouteMatch = { route: Route } | { allow: string } | { internal: true } | null;

const REFUSALS: Record<Refusal["error"], { status: number; code: string; title: string }> = {
  client_not_found: {
    status: 401,
    code: "API-AUTH-401-INVALID-TOKEN",
    title: "Token ausente, inválido ou expirado",
  },
  endpoint_not_found: {
    status: 404,
    code: "API-WEBHOOK-404-NOT-FOUND",
    title: "Destino de webhook não encontrado",
  },
  event_not_found: { status: 404, code: "API-EVENT-404-NOT-FOUND", title: "Evento não encontrado" },
  idempotency_conflict: {
    status: 409,
    code: "API-IDEMPOTENCY-409-BODY-MISMATCH",
    title: "Chave de idempotência usada em outra operação",
  },
  endpoint_limit: {
    status: 422,
    code: "API-WEBHOOK-422-LIMIT",
    title: "Limite de 20 destinos de webhook por ambiente",
  },
  events_invalid: {
    status: 400,
    code: "API-WEBHOOK-400-EVENTS",
    title: "Lista de eventos inválida",
  },
  url_invalid: { status: 400, code: "API-WEBHOOK-400-URL", title: "URL do destino recusada" },
};

const URL_MESSAGES: Record<string, string> = {
  url_invalid: "Informe uma URL válida, com até 2048 caracteres e sem fragmento.",
  https_required: "Use https.",
  port_not_allowed: "Use a porta padrão do https (443).",
  credentials_not_allowed: "Não coloque usuário ou senha na URL.",
  host_not_allowed: "Use um nome público na internet.",
  private_address: "A URL não pode apontar para rede privada, local ou reservada.",
};

function isRefusal(result: object): result is Refusal {
  return "error" in result;
}

// Lista fechada de campos: o que o banco devolver a mais não chega ao parceiro.
function toEndpoint(row: EndpointRow) {
  return {
    id: row.id,
    url: row.url,
    events: row.events,
    enabled: row.enabled,
    createdAt: row.createdAt,
    ...(typeof row.secret === "string" ? { secret: row.secret } : {}),
  };
}

function toEvent(row: EventRow) {
  return {
    id: row.id,
    type: row.type,
    createdAt: row.createdAt,
    apiVersion: row.apiVersion,
    ...(row.accountId ? { accountId: row.accountId } : {}),
    data: row.data,
  };
}

function toQueued(row: Queued) {
  return { eventId: row.eventId, queued: row.queued };
}

function parseJsonObject(raw: string): Record<string, unknown> | null {
  try {
    const value: unknown = JSON.parse(raw);
    if (typeof value !== "object" || value === null || Array.isArray(value)) return null;
    return value as Record<string, unknown>;
  } catch {
    return null;
  }
}

/** Comparação em tempo constante para o segredo da rota interna. */
export function safeEqual(a: string, b: string): boolean {
  const left = new TextEncoder().encode(a);
  const right = new TextEncoder().encode(b);
  let diff = left.length ^ right.length;
  for (let i = 0; i < Math.max(left.length, right.length); i += 1) {
    diff |= (left[i] ?? 0) ^ (right[i] ?? 0);
  }
  return diff === 0;
}

function matchRoute(method: string, pathname: string): RouteMatch {
  const raw = /\/yatta-api-core(\/.*)?$/.exec(pathname)?.[1] ?? "";
  const path = raw.replace(/\/+$/, "").replace(/^\/v1(?=\/|$)/, "");
  if (!path) return null;

  if (path === "/internal/webhook-deliveries/dispatch") {
    return method === "POST" ? { internal: true } : { allow: "POST" };
  }
  if (path === "/me") {
    return method === "GET" ? { route: { op: "me", scope: null } } : { allow: "GET" };
  }
  if (path === "/webhook-endpoints") {
    if (method === "GET") return { route: { op: "listEndpoints", scope: SCOPE_WEBHOOKS } };
    if (method === "POST") return { route: { op: "createEndpoint", scope: SCOPE_WEBHOOKS } };
    return { allow: "GET, POST" };
  }
  const endpoint = /^\/webhook-endpoints\/([^/]+)(\/rotate-secret|\/test)?$/.exec(path);
  if (endpoint) {
    const id = endpoint[1];
    if (!UUID_PATTERN.test(id)) return null;
    if (endpoint[2]) {
      if (method !== "POST") return { allow: "POST" };
      const op = endpoint[2] === "/test" ? "testEndpoint" : "rotateSecret";
      return { route: { op, scope: SCOPE_WEBHOOKS, id } };
    }
    if (method === "GET") return { route: { op: "getEndpoint", scope: SCOPE_WEBHOOKS, id } };
    if (method === "PATCH") return { route: { op: "updateEndpoint", scope: SCOPE_WEBHOOKS, id } };
    if (method === "DELETE") return { route: { op: "deleteEndpoint", scope: SCOPE_WEBHOOKS, id } };
    return { allow: "GET, PATCH, DELETE" };
  }
  if (path === "/events") {
    return method === "GET"
      ? { route: { op: "listEvents", scope: SCOPE_EVENTS } }
      : { allow: "GET" };
  }
  const redeliver = /^\/events\/([^/]+)\/redeliver$/.exec(path);
  if (redeliver) {
    const id = redeliver[1];
    if (!UUID_PATTERN.test(id)) return null;
    if (method !== "POST") return { allow: "POST" };
    return { route: { op: "redeliverEvent", scope: SCOPE_EVENTS, id } };
  }
  if (path === "/usage") {
    return method === "GET" ? { route: { op: "usage", scope: SCOPE_USAGE } } : { allow: "GET" };
  }
  return null;
}

function validateEvents(value: unknown, errors: FieldError[]): string[] | null {
  if (
    !Array.isArray(value) ||
    value.length < 1 ||
    value.length > MAX_EVENTS ||
    value.some(
      (item) => typeof item !== "string" || (item !== "*" && !EVENT_TYPE_PATTERN.test(item)),
    )
  ) {
    errors.push({
      field: "events",
      message: "Informe de 1 a 50 tipos de evento, como life.activated, ou * para todos.",
    });
    return null;
  }
  return [...new Set(value as string[])];
}

function validateUrl(value: unknown, errors: FieldError[]): string | null {
  const check = checkWebhookUrl(value);
  if (!check.ok) {
    errors.push({ field: "url", message: URL_MESSAGES[check.reason] ?? URL_MESSAGES.url_invalid });
    return null;
  }
  return value as string;
}

export function createCoreHandler(deps: CoreDeps) {
  return async (request: Request): Promise<Response> => {
    const requestId = crypto.randomUUID();
    const baseHeaders = { "Cache-Control": "no-store", "X-Request-Id": requestId };

    const reply = (status: number, body: unknown, extra: HeadersInit = {}) =>
      new Response(JSON.stringify(body), {
        status,
        headers: { "Content-Type": "application/json", ...baseHeaders, ...extra },
      });
    const empty = (status: number) => new Response(null, { status, headers: baseHeaders });

    const problem = (
      status: number,
      code: string,
      title: string,
      options: { errors?: FieldError[]; headers?: HeadersInit } = {},
    ) =>
      new Response(
        JSON.stringify({
          type: `/problems/${code}`,
          title,
          status,
          code,
          requestId,
          ...(options.errors ? { errors: options.errors } : {}),
        }),
        {
          status,
          headers: {
            "Content-Type": "application/problem+json",
            ...baseHeaders,
            ...options.headers,
          },
        },
      );

    const invalid = (errors: FieldError[]) =>
      problem(400, "API-REQUEST-400-INVALID", "Requisição inválida", { errors });
    const unauthorized = () =>
      problem(401, "API-AUTH-401-INVALID-TOKEN", "Token ausente, inválido ou expirado", {
        headers: { "WWW-Authenticate": "Bearer" },
      });

    const refused = (refusal: Refusal) => {
      const known = REFUSALS[refusal.error];
      if (known) {
        return known.status === 401
          ? unauthorized()
          : problem(known.status, known.code, known.title);
      }
      deps.log({
        message: "O banco devolveu uma recusa que a API não conhece.",
        code: "yatta_api_core_unknown_refusal",
        requestId,
      });
      return problem(503, "API-CORE-503-UNAVAILABLE", "Serviço indisponível");
    };

    if (!deps.enabled) return problem(503, "API-CORE-503-DISABLED", "API Yatta indisponível");

    try {
      const url = new URL(request.url);
      const match = matchRoute(request.method, url.pathname);
      if (!match) return problem(404, "API-CORE-404-NOT-FOUND", "Recurso não encontrado");
      if ("allow" in match) {
        return problem(405, "API-CORE-405-METHOD", "Método não aceito neste recurso", {
          headers: { Allow: match.allow },
        });
      }

      // Rota interna do despacho: sem Bearer de parceiro, com flag e segredo próprios.
      if ("internal" in match) {
        if (!deps.delivery.enabled) {
          return problem(503, "API-WEBHOOK-503-DISABLED", "Entrega de webhook desligada");
        }
        const secret = deps.delivery.secret ?? "";
        const presented = request.headers.get("x-dispatch-secret") ?? "";
        if (secret.length < 32 || !safeEqual(presented, secret)) {
          return problem(401, "API-WEBHOOK-401-DISPATCH", "Despacho não autorizado");
        }
        return reply(200, await deps.delivery.dispatch(DISPATCH_BATCH));
      }

      const bearer = /^Bearer (\S+)$/i.exec(request.headers.get("authorization") ?? "")?.[1] ?? "";
      if (!TOKEN_PATTERN.test(bearer)) return unauthorized();
      const credential = await deps.introspect(await sha256Hex(bearer));
      if (!credential.active || !credential.api_client_id || !credential.empresa_id) {
        return unauthorized();
      }
      // Credencial de sandbox nunca toca dado real, e o inverso também.
      if (credential.environment !== deps.environment) {
        return problem(
          403,
          "API-AUTH-403-ENVIRONMENT",
          "Credencial de outro ambiente, use o endereço correspondente",
        );
      }

      const { route } = match;
      const scopes = Array.isArray(credential.scopes) ? credential.scopes : [];
      if (route.scope && !scopes.includes(route.scope)) {
        return problem(403, "API-AUTH-403-SCOPE", "Credencial sem o escopo exigido");
      }
      if (!deps.allow(credential.api_client_id)) {
        return problem(429, "API-CORE-429-RATE-LIMIT", "Limite de requisições excedido", {
          headers: { "Retry-After": "60" },
        });
      }

      const scope: CredentialScope = {
        apiClientId: credential.api_client_id,
        empresaId: credential.empresa_id,
      };

      const readPage = (): { limit: number; cursor: string | null } | FieldError[] => {
        const limitParam = url.searchParams.get("limit");
        const limit = limitParam === null ? DEFAULT_LIMIT : Number(limitParam);
        const cursor = url.searchParams.get("cursor");
        const errors: FieldError[] = [];
        if (!Number.isInteger(limit) || limit < 1 || limit > MAX_LIMIT) {
          errors.push({ field: "limit", message: "Use um número de 1 a 200." });
        }
        if (cursor !== null && !UUID_PATTERN.test(cursor)) {
          errors.push({ field: "cursor", message: "Use o cursor devolvido em page.nextCursor." });
        }
        return errors.length ? errors : { limit, cursor };
      };

      if (route.op === "me") {
        const result = await deps.store.me(scope);
        if (isRefusal(result)) return refused(result);
        return reply(200, {
          clientId: result.clientId,
          partnerName: result.partnerName,
          environment: result.environment,
          scopes,
        });
      }

      if (route.op === "listEndpoints") {
        const page = readPage();
        if (Array.isArray(page)) return invalid(page);
        const result = await deps.store.listEndpoints(scope, page);
        if (isRefusal(result)) return refused(result);
        return reply(200, { data: result.data.map(toEndpoint), page: result.page });
      }

      if (route.op === "getEndpoint") {
        const result = await deps.store.getEndpoint(scope, route.id);
        if (isRefusal(result)) return refused(result);
        // Leitura nunca devolve segredo, mesmo que o banco mande.
        const { secret: _secret, ...endpoint } = toEndpoint(result.result) as EndpointRow;
        return reply(200, endpoint);
      }

      if (route.op === "deleteEndpoint") {
        const result = await deps.store.deleteEndpoint(scope, route.id);
        return isRefusal(result) ? refused(result) : empty(204);
      }

      if (route.op === "listEvents") {
        const page = readPage();
        const type = url.searchParams.get("type");
        const errors = Array.isArray(page) ? page : [];
        if (type !== null && !EVENT_TYPE_PATTERN.test(type)) {
          errors.push({ field: "type", message: "Tipo de evento desconhecido." });
        }
        if (errors.length || Array.isArray(page)) return invalid(errors);
        const result = await deps.store.listEvents(scope, { ...page, type });
        if (isRefusal(result)) return refused(result);
        return reply(200, { data: result.data.map(toEvent), page: result.page });
      }

      if (route.op === "usage") {
        const period = url.searchParams.get("period");
        if (period === null || !PERIOD_PATTERN.test(period)) {
          return invalid([{ field: "period", message: "Informe o mês no formato AAAA-MM." }]);
        }
        const result = await deps.store.usage(scope, period);
        if (isRefusal(result)) return refused(result);
        return reply(200, {
          period: result.period,
          metrics: result.metrics.map((m) => ({
            product: m.product,
            metric: m.metric,
            quantity: m.quantity,
          })),
        });
      }

      // A partir daqui as rotas são escritas: corpo limitado e Idempotency-Key obrigatória.
      const raw = await readBodyLimited(request, MAX_BODY_BYTES);
      if (raw === null) {
        return problem(413, "API-REQUEST-413-TOO-LARGE", "Corpo da requisição muito grande");
      }
      const needsBody = route.op === "createEndpoint" || route.op === "updateEndpoint";
      let body: Record<string, unknown> = {};
      if (raw.trim() || needsBody) {
        const contentType = request.headers.get("content-type") ?? "";
        const parsed = contentType.toLowerCase().startsWith("application/json")
          ? parseJsonObject(raw)
          : null;
        if (!parsed) {
          return problem(400, "API-REQUEST-400-INVALID-JSON", "Envie um objeto JSON no corpo");
        }
        body = parsed;
      }

      const idempotencyKey = request.headers.get("idempotency-key") ?? "";
      if (!idempotencyKey) {
        return problem(400, "API-IDEMPOTENCY-400-REQUIRED", "Envie o cabeçalho Idempotency-Key");
      }
      if (!IDEMPOTENCY_PATTERN.test(idempotencyKey)) {
        return problem(400, "API-IDEMPOTENCY-400-INVALID", "Idempotency-Key fora do formato");
      }
      const requestHash = await sha256Hex(`${request.method}\n${url.pathname}\n${raw}`);
      const key: WriteKey = { idempotencyKey, requestHash };
      const replayHeaders = (result: { replayed?: boolean }): HeadersInit =>
        result.replayed ? { "Idempotency-Replayed": "true" } : {};

      if (route.op === "createEndpoint") {
        const errors: FieldError[] = [];
        const target = validateUrl(body.url, errors);
        const events = validateEvents(body.events, errors);
        if (errors.length || !target || !events) return invalid(errors);
        const result = await deps.store.createEndpoint(scope, { ...key, url: target, events });
        if (isRefusal(result)) return refused(result);
        return reply(201, toEndpoint(result.result), replayHeaders(result));
      }

      if (route.op === "updateEndpoint") {
        const errors: FieldError[] = [];
        const target = body.url === undefined ? null : validateUrl(body.url, errors);
        const events = body.events === undefined ? null : validateEvents(body.events, errors);
        if (body.enabled !== undefined && typeof body.enabled !== "boolean") {
          errors.push({ field: "enabled", message: "Use true ou false." });
        }
        if (body.url === undefined && body.events === undefined && body.enabled === undefined) {
          errors.push({ field: "body", message: "Envie url, events ou enabled." });
        }
        if (errors.length) return invalid(errors);
        const result = await deps.store.updateEndpoint(scope, {
          ...key,
          endpointId: route.id,
          url: target,
          events,
          enabled: typeof body.enabled === "boolean" ? body.enabled : null,
        });
        if (isRefusal(result)) return refused(result);
        const { secret: _secret, ...endpoint } = toEndpoint(result.result) as EndpointRow;
        return reply(200, endpoint, replayHeaders(result));
      }

      if (route.op === "rotateSecret") {
        const result = await deps.store.rotateSecret(scope, { ...key, endpointId: route.id });
        if (isRefusal(result)) return refused(result);
        return reply(200, toEndpoint(result.result), replayHeaders(result));
      }

      if (route.op === "testEndpoint") {
        const result = await deps.store.testEndpoint(scope, { ...key, endpointId: route.id });
        if (isRefusal(result)) return refused(result);
        return reply(202, toQueued(result.result), replayHeaders(result));
      }

      const result = await deps.store.redeliverEvent(scope, { ...key, eventId: route.id });
      if (isRefusal(result)) return refused(result);
      return reply(202, toQueued(result.result), replayHeaders(result));
    } catch {
      deps.log({
        message: "Não consegui atender a API Yatta porque o banco não respondeu.",
        code: "yatta_api_core_failed",
        requestId,
      });
      return problem(503, "API-CORE-503-UNAVAILABLE", "Serviço indisponível");
    }
  };
}
