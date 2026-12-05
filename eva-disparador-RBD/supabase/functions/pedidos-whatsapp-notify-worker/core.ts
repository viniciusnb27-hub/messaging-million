// Worker dos avisos de pedido por WhatsApp (MobiPedidos, Trem 1).
// Um ciclo: purge -> claim -> envio por instância (jitter 2-6 s, no máximo 20/min) -> finish.
// Chamado pelo agendador com credencial de serviço. Desligado até EVA_PEDIDOS_WHATSAPP_ENABLED=true.
// `last_error` recebe só um código estável (nunca telefone, nome, texto ou corpo do provedor).
import { buildNotifyText, safeErrorCode } from "../_shared/pedidos-whatsapp-shared.ts";

export type RpcResult = { data: unknown; error: { message?: string; code?: string } | null };
export type RpcClient = {
  rpc: (fn: string, args: Record<string, unknown>) => PromiseLike<RpcResult>;
};

export type ClaimedNotification = {
  event_id: string;
  order_id: string;
  restaurant_id: string;
  empresa_id: string | null;
  device_id: string;
  kind: string;
  phone_e164: string;
  order_number: string | number;
  store_name: string;
  tracking_url?: string | null;
  store_menu_url?: string | null;
  customer_first_name?: string | null;
  courier_tracking_url?: string | null;
  eta_minutes?: number | null;
};

export interface WorkerDeps {
  enabled: boolean;
  authorize: (req: Request) => Promise<boolean>;
  service: () => RpcClient | null;
  /** Envia pelo deliverTextMessage na instância da loja. Lança em caso de falha. */
  send: (input: {
    deviceId: string;
    empresaId: string | null;
    number: string;
    text: string;
    idempotencyKey: string;
  }) => Promise<void>;
  now?: () => number;
  sleep?: (ms: number) => Promise<void>;
  random?: () => number;
  claimLimit?: number;
  perMinute?: number;
  jitterMinMs?: number;
  jitterMaxMs?: number;
  budgetMs?: number;
  log?: (event: Record<string, unknown>) => void;
}

const HEADERS = { "content-type": "application/json; charset=utf-8", "cache-control": "no-store" };
const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: HEADERS });

export type CycleReport = {
  claimed: number;
  sent: number;
  failed: number;
  deferred: number;
  purged: boolean;
};

export function createNotifyWorker(deps: WorkerDeps) {
  const now = deps.now ?? (() => Date.now());
  const sleep = deps.sleep ?? ((ms: number) => new Promise<void>((r) => setTimeout(r, ms)));
  const random = deps.random ?? Math.random;
  const limit = deps.claimLimit ?? 20;
  const perMinute = deps.perMinute ?? 20;
  const jMin = deps.jitterMinMs ?? 2000;
  const jMax = deps.jitterMaxMs ?? 6000;
  const budget = deps.budgetMs ?? 100_000;
  const log = (e: Record<string, unknown>) => deps.log?.(e);

  async function finish(client: RpcClient, eventId: string, ok: boolean, error: string | null) {
    const r = await client.rpc("whatsapp_notify_finish", {
      p_event_id: eventId,
      p_ok: ok,
      p_error: error,
    });
    if (r.error) log({ at: "finish", event_id: eventId, error: "rpc" });
  }

  async function runCycle(client: RpcClient): Promise<CycleReport> {
    const report: CycleReport = { claimed: 0, sent: 0, failed: 0, deferred: 0, purged: false };
    const started = now();

    // Purge a cada ciclo, mesmo que o claim falhe depois.
    try {
      const purge = await client.rpc("whatsapp_purge_expired", {});
      report.purged = !purge.error;
    } catch {
      report.purged = false;
    }

    const claimed = await client.rpc("whatsapp_notify_claim", { p_limit: limit });
    if (claimed.error) throw new Error("MP-WA-503-CLAIM");
    const items = (Array.isArray(claimed.data) ? claimed.data : []) as ClaimedNotification[];
    report.claimed = items.length;

    const byDevice = new Map<string, ClaimedNotification[]>();
    for (const item of items) {
      const list = byDevice.get(item.device_id) ?? [];
      list.push(item);
      byDevice.set(item.device_id, list);
    }

    // Uma fila sequencial por instância; instâncias diferentes andam em paralelo.
    await Promise.all(
      [...byDevice.values()].map(async (queue) => {
        const sentAt: number[] = [];
        for (let i = 0; i < queue.length; i++) {
          const item = queue[i];
          // Teto por minuto: espera a janela liberar; sem tempo no orçamento, devolve para retentativa.
          const windowStart = () => sentAt.filter((t) => now() - t < 60_000);
          let recent = windowStart();
          if (recent.length >= perMinute) {
            const wait = recent[0] + 60_000 - now();
            if (now() - started + wait > budget) {
              report.deferred += 1;
              await finish(client, item.event_id, false, "MP-WA-429-RATE_DEFERRED");
              continue;
            }
            await sleep(Math.max(wait, 0));
            recent = windowStart();
          }
          if (now() - started > budget) {
            report.deferred += 1;
            await finish(client, item.event_id, false, "MP-WA-503-BUDGET");
            continue;
          }
          if (sentAt.length > 0) {
            await sleep(Math.floor(jMin + random() * (jMax - jMin)));
          }

          const text = buildNotifyText({
            kind: item.kind,
            firstName: item.customer_first_name,
            orderNumber: item.order_number,
            storeName: item.store_name,
            trackingUrl: item.tracking_url,
            courierTrackingUrl: item.courier_tracking_url,
            etaMinutes: item.eta_minutes,
          });
          if (!text) {
            report.failed += 1;
            await finish(client, item.event_id, false, "MP-WA-400-KIND");
            continue;
          }
          try {
            await deps.send({
              deviceId: item.device_id,
              empresaId: item.empresa_id,
              number: item.phone_e164.replace(/^\+/, ""),
              text,
              idempotencyKey: `mpwa:${item.event_id}`,
            });
            sentAt.push(now());
            report.sent += 1;
            await finish(client, item.event_id, true, null);
          } catch (error) {
            sentAt.push(now());
            report.failed += 1;
            await finish(client, item.event_id, false, safeErrorCode(error));
          }
        }
      }),
    );
    return report;
  }

  return async function handler(req: Request): Promise<Response> {
    if (!deps.enabled) return json(503, { code: "MP-WA-503-DISABLED" });
    if (req.method !== "POST") return json(405, { code: "MP-WA-405-METHOD" });
    if (!(await deps.authorize(req))) return json(401, { code: "MP-WA-401-AUTH" });
    const client = deps.service();
    if (!client) return json(503, { code: "MP-WA-503-UNAVAILABLE" });
    try {
      return json(200, await runCycle(client));
    } catch (e) {
      const message = e instanceof Error ? e.message : "";
      log({ at: "cycle", error: /^MP-WA-/.test(message) ? message : "unexpected" });
      return json(/^MP-WA-503/.test(message) ? 503 : 500, {
        code: /^MP-WA-\d{3}-[A-Z_]+$/.test(message) ? message : "MP-WA-500-INTERNAL",
      });
    }
  };
}
