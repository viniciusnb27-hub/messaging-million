// Edge pedidos-whatsapp: conexão do WhatsApp da loja (QR code, UAZAPI) no MobiPedidos. Trem 1.
//
//   POST /connect      cria ou reaproveita a instância da empresa da loja e devolve o QR
//   GET  /status       consulta o provedor, atualiza a conexão e devolve {status, phone_masked?}
//   POST /disconnect   desconecta e grava `disconnected`
//
// A loja vem no corpo (`restaurant_id`) ou na query; o dono/gerente é conferido no banco com o JWT
// do usuário antes de qualquer efeito. Desligada até EVA_PEDIDOS_WHATSAPP_ENABLED=true (fail closed).
// Erros no formato MP-WA-<http>-<CODE>. Nunca devolve token de dispositivo nem corpo do provedor.
import { maskPhone } from "../_shared/pedidos-whatsapp-shared.ts";

export type RpcResult = { data: unknown; error: { message?: string; code?: string } | null };
export type RpcClient = {
  rpc: (fn: string, args: Record<string, unknown>) => PromiseLike<RpcResult>;
};

export type ConnectionStatus = "pending_qr" | "connected" | "disconnected" | "paused";

/** Porta do provedor (UAZAPI): a implementação real fica no index.ts, os testes usam um fake. */
export interface InstancePort {
  /** Cria o dispositivo da empresa (credencial, vínculo e webhook) e devolve o id. */
  createInstance(input: {
    restaurantId: string;
    empresaId: string;
    userId: string;
  }): Promise<{ deviceId: string }>;
  connect(deviceId: string): Promise<{
    status: "connected" | "connecting";
    qrCode?: string | null;
    pairCode?: string | null;
    phone?: string | null;
  }>;
  status(
    deviceId: string,
  ): Promise<{ status: "connected" | "disconnected"; phone?: string | null }>;
  disconnect(deviceId: string): Promise<void>;
}

export interface WhatsappDeps {
  enabled: boolean;
  /** Valida o JWT e devolve o usuário; null = inválido. */
  authenticate: (authorization: string) => Promise<{ userId: string } | null>;
  /** Cliente com o JWT do usuário (schema pedidos). */
  user: (authorization: string) => RpcClient | null;
  /** Cliente service role (schema pedidos). */
  service: () => RpcClient | null;
  instances: InstancePort;
  allowedOrigins: string[];
  log?: (event: Record<string, unknown>) => void;
}

/** RPC existente (migração 20261110121000) que confere dono/admin da loja pelo JWT. */
export const AUTHORIZE_RPC = "mobipedidos_od_authorize_credentials";

const JSON_HEADERS = {
  "content-type": "application/json; charset=utf-8",
  "cache-control": "no-store",
};

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

type Connection = {
  restaurant_id?: string;
  empresa_id?: string | null;
  device_id?: string | null;
  status?: string | null;
  risk_terms_accepted_at?: string | null;
  capability_enabled?: boolean | null;
};

function json(status: number, body: unknown, extra: Record<string, string> = {}): Response {
  return new Response(JSON.stringify(body), { status, headers: { ...JSON_HEADERS, ...extra } });
}

function fail(status: number, code: string, headers: Record<string, string>): Response {
  return json(status, { code: `MP-WA-${status}-${code}` }, headers);
}

function stripDataUrl(qr: string | null | undefined): string | null {
  if (!qr) return null;
  return qr.replace(/^data:image\/[a-z0-9.+-]+;base64,/i, "");
}

export function createWhatsappHandler(deps: WhatsappDeps) {
  const log = (e: Record<string, unknown>) => deps.log?.(e);
  const inFlight = new Set<string>();

  function cors(req: Request): Record<string, string> {
    const origin = req.headers.get("origin");
    if (origin && deps.allowedOrigins.includes(origin)) {
      return {
        "access-control-allow-origin": origin,
        "access-control-allow-headers": "content-type, authorization",
        "access-control-allow-methods": "GET, POST, OPTIONS",
        vary: "Origin",
      };
    }
    return { vary: "Origin" };
  }

  async function rpc(client: RpcClient, fn: string, args: Record<string, unknown>) {
    const r = await client.rpc(fn, args);
    return { data: r.data as unknown, error: r.error ? (r.error.message ?? "error") : null };
  }

  async function upsert(
    service: RpcClient,
    restaurantId: string,
    deviceId: string | null,
    status: ConnectionStatus,
  ) {
    const r = await rpc(service, "whatsapp_connection_upsert", {
      p_restaurant_id: restaurantId,
      p_device_id: deviceId,
      p_status: status,
    });
    if (r.error) throw new Error("MP-WA-500-UPSERT");
  }

  async function handle(req: Request, path: string, headers: Record<string, string>) {
    const authz = req.headers.get("authorization");
    if (!authz || !/^Bearer\s+\S+$/i.test(authz)) return fail(401, "AUTH", headers);
    const user = deps.user(authz);
    const service = deps.service();
    if (!user || !service) return fail(503, "UNAVAILABLE", headers);
    const identity = await deps.authenticate(authz);
    if (!identity) return fail(401, "AUTH", headers);

    const url = new URL(req.url);
    const body =
      req.method === "POST"
        ? ((await req.json().catch(() => ({}))) as Record<string, unknown> | null)
        : null;
    const restaurantId = body?.restaurant_id ?? url.searchParams.get("restaurant_id");
    if (typeof restaurantId !== "string" || !UUID.test(restaurantId)) {
      return fail(400, "PAYLOAD", headers);
    }

    // Dono/gerente da loja, conferido no banco com o JWT do usuário.
    const authorized = await rpc(user, AUTHORIZE_RPC, { p_restaurant_id: restaurantId });
    if (authorized.error) {
      const forbidden = /403|FORBIDDEN/.test(authorized.error);
      return forbidden ? fail(403, "FORBIDDEN", headers) : fail(503, "UNAVAILABLE", headers);
    }

    const got = await rpc(service, "whatsapp_connection_get", { p_restaurant_id: restaurantId });
    if (got.error) return fail(503, "UNAVAILABLE", headers);
    const row = (Array.isArray(got.data) ? got.data[0] : got.data) as Connection | null;
    const conn: Connection = row && typeof row === "object" ? row : {};
    const deviceId = typeof conn.device_id === "string" ? conn.device_id : null;
    const current = (conn.status as ConnectionStatus | null) ?? "disconnected";

    if (path === "/connect") {
      if (!conn.risk_terms_accepted_at) return fail(409, "TERMS", headers);
      if (conn.capability_enabled !== true) return fail(403, "CAPABILITY", headers);
      if (typeof conn.empresa_id !== "string") return fail(409, "NO_COMPANY", headers);
      if (inFlight.has(restaurantId)) return fail(409, "IN_PROGRESS", headers);
      inFlight.add(restaurantId);
      try {
        let id = deviceId;
        if (!id) {
          id = (
            await deps.instances.createInstance({
              restaurantId,
              empresaId: conn.empresa_id,
              userId: identity.userId,
            })
          ).deviceId;
          await upsert(service, restaurantId, id, "pending_qr");
        }
        const connected = await deps.instances.connect(id);
        if (connected.status === "connected") {
          await upsert(service, restaurantId, id, "connected");
          return json(
            200,
            { status: "connected", phone_masked: maskPhone(connected.phone) ?? undefined },
            headers,
          );
        }
        await upsert(service, restaurantId, id, "pending_qr");
        return json(
          200,
          {
            status: "pending_qr",
            qr_code_base64: stripDataUrl(connected.qrCode) ?? undefined,
            pairing_code: connected.pairCode ?? undefined,
          },
          headers,
        );
      } finally {
        inFlight.delete(restaurantId);
      }
    }

    if (path === "/status") {
      if (!deviceId) return json(200, { status: current }, headers);
      const live = await deps.instances.status(deviceId);
      let next: ConnectionStatus;
      if (live.status === "connected") next = "connected";
      else next = current === "pending_qr" ? "pending_qr" : "disconnected";
      if (next !== current) await upsert(service, restaurantId, deviceId, next);
      return json(200, { status: next, phone_masked: maskPhone(live.phone) ?? undefined }, headers);
    }

    // /disconnect
    if (deviceId) await deps.instances.disconnect(deviceId);
    await upsert(service, restaurantId, deviceId, "disconnected");
    return json(200, { status: "disconnected" }, headers);
  }

  return async function handler(req: Request): Promise<Response> {
    const headers = cors(req);
    if (req.method === "OPTIONS") return new Response(null, { status: 204, headers });
    if (!deps.enabled) return fail(503, "DISABLED", headers);
    const url = new URL(req.url);
    const i = url.pathname.indexOf("/pedidos-whatsapp");
    const path =
      (i >= 0 ? url.pathname.slice(i + "/pedidos-whatsapp".length) : url.pathname).replace(
        /\/+$/,
        "",
      ) || "/";
    const known =
      (req.method === "POST" && (path === "/connect" || path === "/disconnect")) ||
      (req.method === "GET" && path === "/status");
    if (!known) return fail(404, "ROUTE", headers);
    try {
      return await handle(req, path, headers);
    } catch (e) {
      // Só o nome/código estável: nada de corpo do provedor, telefone ou token.
      const message = e instanceof Error ? e.message : "";
      log({ at: "handler", path, error: /^MP-WA-/.test(message) ? message : "unexpected" });
      const providerStatus = (e as { status?: unknown })?.status;
      if (typeof providerStatus === "number" && providerStatus >= 400) {
        return fail(502, "PROVIDER", headers);
      }
      return fail(500, "INTERNAL", headers);
    }
  };
}
