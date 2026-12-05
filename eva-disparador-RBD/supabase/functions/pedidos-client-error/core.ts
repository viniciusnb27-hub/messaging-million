import {
  clientIp,
  parseOrigins,
  type RateLimiter,
  type RpcClient,
} from "../pedidos-order-core/core.ts";

export { parseOrigins };

export type ClientErrorDeps = {
  /** EVA_PEDIDOS_CLIENT_ERROR_ENABLED. Desligado: 503 e nada é gravado. */
  enabled: boolean;
  client: () => RpcClient | null;
  allowedOrigins: string[];
  limiter: RateLimiter;
  now?: () => number;
  /** Log estruturado (stderr). Um evento `client_error` por erro novo: base do alerta. */
  log?: (event: Record<string, unknown>) => void;
};

const MAX_BODY_BYTES = 8 * 1024;
const SOURCES = new Set(["boundary", "window", "promise"]);
const BODY_KEYS = new Set(["message", "stack", "route", "source", "release"]);

function cors(req: Request, allowed: string[]): Record<string, string> {
  const origin = req.headers.get("Origin");
  const headers: Record<string, string> = { Vary: "Origin" };
  if (origin && allowed.includes(origin)) {
    headers["Access-Control-Allow-Origin"] = origin;
    headers["Access-Control-Allow-Methods"] = "POST, OPTIONS";
    headers["Access-Control-Allow-Headers"] = "authorization, apikey, content-type, x-client-info";
    headers["Access-Control-Max-Age"] = "600";
  }
  return headers;
}

function text(value: unknown, max: number): string | null {
  return typeof value === "string" ? value.slice(0, max) : null;
}

// Ordem importa: URL e token saem antes dos números, senão sobra pedaço do segredo.
const PII_PATTERNS: Array<[RegExp, string]> = [
  [/\?[^\s"'`)]*/g, "?[query]"],
  [/\bBearer\s+[A-Za-z0-9._~+/=-]+/gi, "Bearer [token]"],
  [/\beyJ[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+){1,2}/g, "[token]"],
  [/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/g, "[email]"],
  [/\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b/gi, "[id]"],
  [/\b[A-Za-z0-9_-]{43}\b/g, "[token]"],
  [/\b\d{2}\.?\d{3}\.?\d{3}\/?\d{4}-?\d{2}\b/g, "[documento]"],
  [/\b\d{3}\.?\d{3}\.?\d{3}-?\d{2}\b/g, "[documento]"],
  [/(?:\+?\d{1,3}[\s.-]?)?\(?\b\d{2}\)?[\s.-]?9?\d{4}[\s.-]?\d{4}\b/g, "[telefone]"],
];

/** O SPA já limpa, mas o cliente não é confiável: nada de PII chega ao log nem ao banco. */
export function scrubPii(value: string): string {
  return PII_PATTERNS.reduce((out, [pattern, mask]) => out.replace(pattern, mask), value);
}

function scrubbed(value: unknown, max: number): string | null {
  return typeof value === "string" ? scrubPii(value).slice(0, max) : null;
}

/** Recebe erro do SPA do lojista. Aceita só os campos conhecidos; nada de corpo de pedido. */
export function createClientErrorHandler(deps: ClientErrorDeps) {
  const now = deps.now ?? (() => Date.now());
  const log = deps.log ?? (() => {});

  return async (req: Request): Promise<Response> => {
    const json = (status: number, body: unknown, extra: Record<string, string> = {}) =>
      new Response(JSON.stringify(body), {
        status,
        headers: {
          ...cors(req, deps.allowedOrigins),
          "Content-Type": "application/json; charset=utf-8",
          "Cache-Control": "no-store",
          "X-Content-Type-Options": "nosniff",
          ...extra,
        },
      });

    if (req.method === "OPTIONS")
      return new Response(null, { status: 204, headers: cors(req, deps.allowedOrigins) });
    if (!deps.enabled) return json(503, { ok: false, code: "MP-CLIENT-503-DISABLED" });
    if (req.method !== "POST")
      return json(405, { ok: false, code: "MP-CLIENT-405-METHOD" }, { Allow: "POST, OPTIONS" });
    const origin = req.headers.get("Origin");
    if (!origin || !deps.allowedOrigins.includes(origin))
      return json(403, { ok: false, code: "MP-CLIENT-403-ORIGIN" });

    const limit = await deps.limiter(`client-error:${clientIp(req)}`, now());
    if (!limit.allowed) {
      return json(
        429,
        { ok: false, code: "MP-CLIENT-429-RATE_LIMIT" },
        { "Retry-After": String(limit.retryAfterSeconds) },
      );
    }

    const raw = await req.text().catch(() => "");
    if (raw.length === 0 || raw.length > MAX_BODY_BYTES)
      return json(400, { ok: false, code: "MP-CLIENT-400-PAYLOAD" });
    let body: unknown;
    try {
      body = JSON.parse(raw);
    } catch {
      return json(400, { ok: false, code: "MP-CLIENT-400-PAYLOAD" });
    }
    if (typeof body !== "object" || body === null || Array.isArray(body)) {
      return json(400, { ok: false, code: "MP-CLIENT-400-PAYLOAD" });
    }
    const record = body as Record<string, unknown>;
    if (Object.keys(record).some((key) => !BODY_KEYS.has(key)))
      return json(400, { ok: false, code: "MP-CLIENT-400-PAYLOAD" });

    const message = scrubbed(record.message, 300)?.trim();
    const source = text(record.source, 20);
    if (!message || !source || !SOURCES.has(source))
      return json(400, { ok: false, code: "MP-CLIENT-400-PAYLOAD" });

    const client = deps.client();
    if (!client) return json(503, { ok: false, code: "MP-CLIENT-503-UNCONFIGURED" });
    const args = {
      p_message: message,
      p_stack: scrubbed(record.stack, 1500),
      p_route: scrubbed(record.route, 200) ?? "/",
      p_source: source,
      p_release: scrubbed(record.release, 80),
    };
    const { data, error } = await client.rpc("mobipedidos_log_client_error", args);
    if (error) {
      log({ event: "client_error_store_failed", code: error.code ?? "unknown" });
      return json(500, { ok: false, code: "MP-CLIENT-500-INTERNAL" });
    }
    const logged =
      typeof data === "object" &&
      data !== null &&
      (data as Record<string, unknown>).logged === true;
    if (logged)
      log({ event: "client_error", source, route: args.p_route, release: args.p_release, message });
    return json(202, { ok: true });
  };
}
