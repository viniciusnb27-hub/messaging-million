import {
  type ConsumerPixProvider,
  parsePixAccountSecret,
  type PixChargeState,
  type PixEventType,
  type PixProviderFactory,
  type PixWebhookEvent,
} from "../_shared/pedidos-pix/provider.ts";

// Webhook e worker do Pix do consumidor (verify_jwt = false).
//   POST /webhook?conta=<id> token por conta, conferido em SQL pelo sha256. O corpo não é a fonte
//                            da verdade: status e valor vêm da API do gateway, pela conta do evento.
//   POST /worker             só com x-eva-internal-secret: expira, cancela, confere e estorna.
// Corpo, chave e token nunca são logados nem devolvidos. EVA_MOBIPEDIDOS_PIX_ENABLED não chega aqui:
// ela bloqueia só a criação de cobrança, e o que já foi despachado precisa terminar.

type RpcResult = { data: unknown; error: { message?: string } | null };
export type PaymentsRpc = {
  rpc: (fn: string, args: Record<string, unknown>) => PromiseLike<RpcResult>;
};

export type PaymentsDeps = {
  client: () => PaymentsRpc | null;
  providers: PixProviderFactory;
  workerSecret: string | undefined;
  log?: (event: Record<string, unknown>) => void;
};

const MAX_BODY_BYTES = 64 * 1024;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const TOKEN = /^[\x21-\x7e]{16,512}$/;

const json = (status: number, body: Record<string, unknown>) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store" },
  });
const notFound = () => json(404, { error: "not_found" });
const unavailable = () => json(503, { error: "unavailable" });

const isRecord = (value: unknown): value is Record<string, unknown> =>
  typeof value === "object" && value !== null && !Array.isArray(value);

async function sha256Hex(data: Uint8Array): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new Uint8Array(data));
  return Array.from(new Uint8Array(digest), (byte) => byte.toString(16).padStart(2, "0")).join("");
}

function sameSecret(left: string, right: string): boolean {
  if (left.length !== right.length) return false;
  let mismatch = 0;
  for (let index = 0; index < left.length; index += 1) {
    mismatch |= left.charCodeAt(index) ^ right.charCodeAt(index);
  }
  return mismatch === 0;
}

async function rpc(client: PaymentsRpc, fn: string, args: Record<string, unknown>) {
  const { data, error } = await client.rpc(fn, args);
  if (error) throw new Error("rpc_failed");
  return data;
}

async function accountProvider(
  client: PaymentsRpc,
  providers: PixProviderFactory,
  accountId: string,
): Promise<ConsumerPixProvider | null> {
  const secret = parsePixAccountSecret(
    await rpc(client, "mobipedidos_payment_account_secret", { p_account_id: accountId }),
  );
  return secret ? providers(secret) : null;
}

/** Só PAYMENT_CONFIRMED e REFUND_CONFIRMED mexem em dinheiro: esses a API precisa confirmar. */
const REQUIRED_STATE: Partial<Record<PixEventType, PixChargeState>> = {
  PAYMENT_CONFIRMED: "PAID",
  REFUND_CONFIRMED: "REFUNDED",
};

async function verifiedEvent(
  provider: ConsumerPixProvider,
  event: PixWebhookEvent,
): Promise<{ type: PixEventType; amountCents: bigint | null }> {
  const required = REQUIRED_STATE[event.type];
  if (!required) return { type: event.type, amountCents: null };
  const charge = await provider.readCharge(event.providerChargeId);
  // Evento e API discordam: registra e não aplica. A conciliação pega o estado real depois.
  if (charge.state !== required) return { type: "OBSERVE", amountCents: null };
  return { type: event.type, amountCents: charge.amountCents };
}

async function handleWebhook(request: Request, deps: PaymentsDeps): Promise<Response> {
  const accountId = new URL(request.url).searchParams.get("conta") ?? "";
  if (!UUID.test(accountId)) return notFound();
  const length = Number(request.headers.get("content-length") ?? "0");
  if (Number.isFinite(length) && length > MAX_BODY_BYTES) return notFound();
  const rawBody = new Uint8Array(await request.arrayBuffer());
  if (rawBody.byteLength > MAX_BODY_BYTES) return notFound();

  const client = deps.client();
  if (!client) return unavailable();

  const token = (
    request.headers.get("asaas-access-token") ??
    request.headers.get("x-eva-paglog-token") ??
    ""
  ).trim();
  const tokenHash = TOKEN.test(token) ? await sha256Hex(new TextEncoder().encode(token)) : null;

  let provider: ConsumerPixProvider | null;
  try {
    const decision = await rpc(client, "mobipedidos_payment_webhook_account", {
      p_account_id: accountId,
      p_token_sha256: tokenHash,
    });
    if (!isRecord(decision)) return unavailable();
    if (decision.accepted !== true) {
      return decision.reason === "unauthorized" ? json(401, { error: "unauthorized" }) : notFound();
    }
    provider = await accountProvider(client, deps.providers, accountId);
  } catch {
    return unavailable();
  }
  if (!provider) return unavailable();

  let event: PixWebhookEvent | null;
  try {
    const headers: Record<string, string> = {};
    request.headers.forEach((value, key) => {
      headers[key] = value;
    });
    event = await provider.parseWebhook({ headers, rawBody });
  } catch {
    // Assinatura do provedor não confere.
    return json(401, { error: "unauthorized" });
  }
  if (!event) return json(400, { error: "invalid_event" });

  try {
    const { type, amountCents } = await verifiedEvent(provider, event);
    const result = await rpc(client, "mobipedidos_payment_event_apply", {
      p_account_id: accountId,
      p_event: {
        provider_event_id: event.eventId,
        event_type: type,
        provider_charge_id: event.providerChargeId,
        amount_cents: amountCents === null ? null : amountCents.toString(),
        payload_sha256: await sha256Hex(rawBody),
      },
    });
    if (!isRecord(result)) return unavailable();
    return json(200, { received: true, duplicate: result.duplicate === true });
  } catch {
    // 503: o gateway repete e o evento ainda não foi gravado.
    deps.log?.({ event: "pedidos_payments.webhook_failed" });
    return unavailable();
  }
}

const RECONCILE_EVENT: Partial<Record<PixChargeState, PixEventType>> = {
  PAID: "PAYMENT_CONFIRMED",
  REFUNDED: "REFUND_CONFIRMED",
  CANCELLED: "CHARGE_CANCELLED",
};

const coded = (code: string) => Object.assign(new Error(code), { code });

const errorCode = (error: unknown) => {
  const code = (error as { code?: unknown } | null)?.code;
  return typeof code === "string" ? code.slice(0, 80) : "gateway_error";
};

type Item = Record<string, unknown>;
const items = (value: unknown): Item[] => (Array.isArray(value) ? value.filter(isRecord) : []);

export async function runPixWorker(
  client: PaymentsRpc,
  providers: PixProviderFactory,
  log: (event: Record<string, unknown>) => void = () => {},
) {
  const receipt = { expired: 0, cancelled: 0, reconciled: 0, refunded: 0, failures: 0 };
  const expired = await rpc(client, "mobipedidos_pix_expire_due", { p_limit: 100 });
  if (isRecord(expired) && typeof expired.expired === "number") receipt.expired = expired.expired;

  const queue = await rpc(client, "mobipedidos_pix_worker_queue", { p_limit: 50 });
  if (!isRecord(queue)) throw new Error("bad_queue");

  const open = (item: Item) => accountProvider(client, providers, String(item.account_id));
  const guarded = async (kind: string, work: () => Promise<void>) => {
    try {
      await work();
    } catch (error) {
      receipt.failures += 1;
      log({ event: "pedidos_payments.worker_item_failed", kind, code: errorCode(error) });
    }
  };

  for (const item of items(queue.cancels)) {
    await guarded("cancel", async () => {
      const provider = await open(item);
      if (!provider) throw new Error("provider_unavailable");
      await provider.cancel(String(item.provider_charge_id), `cancel:${String(item.charge_id)}`);
      await rpc(client, "mobipedidos_pix_charge_gateway_cancelled", {
        p_charge_id: item.charge_id,
      });
      receipt.cancelled += 1;
    });
  }

  for (const item of items(queue.reconcile)) {
    await guarded("reconcile", async () => {
      const provider = await open(item);
      if (!provider) throw new Error("provider_unavailable");
      const charge = await provider.readCharge(String(item.provider_charge_id));
      const type = RECONCILE_EVENT[charge.state];
      if (!type) return;
      await rpc(client, "mobipedidos_payment_event_apply", {
        p_account_id: item.account_id,
        p_event: {
          provider_event_id: `reconcile:${String(item.charge_id)}:${charge.state}`,
          event_type: type,
          provider_charge_id: item.provider_charge_id,
          amount_cents: charge.amountCents.toString(),
        },
      });
      receipt.reconciled += 1;
    });
  }

  for (const item of items(queue.refunds)) {
    const providerChargeId = String(item.provider_charge_id);
    const record = (outcome: string, providerRefundId: string | null, code: string | null) =>
      rpc(client, "mobipedidos_pix_refund_record", {
        p_refund_id: item.refund_id,
        p_outcome: outcome,
        p_provider_refund_id: providerRefundId,
        p_error_code: code,
      });
    await guarded("refund", async () => {
      try {
        // Falha ao abrir a conta também conta tentativa: sem isso o estorno ficava em processing.
        const provider = await open(item);
        if (!provider) throw coded("provider_unavailable");
        // Tentativa anterior pode ter dado certo sem resposta: olha antes de qualquer POST.
        const charge = await provider.readCharge(providerChargeId);
        if (charge.state === "REFUNDED") {
          await record("completed", null, null);
          receipt.refunded += 1;
          return;
        }
        if (charge.state === "REFUNDING") {
          await record("pending", null, null);
          return;
        }
        // Contestação, cancelada ou estado desconhecido: não move dinheiro. Esgota e vai para pessoa.
        if (charge.state !== "PAID") throw coded(`refund_blocked_${charge.state.toLowerCase()}`);
        const refund = await provider.refund({
          providerChargeId,
          amountCents: BigInt(String(item.amount_cents)),
          idempotencyKey: `refund:${String(item.refund_id)}`,
        });
        await record(refund.outcome, refund.providerRefundId, null);
        if (refund.outcome === "completed") receipt.refunded += 1;
      } catch (error) {
        await record("failed", null, errorCode(error));
        throw error;
      }
    });
  }
  return receipt;
}

export function createPaymentsHandler(deps: PaymentsDeps) {
  return async (request: Request): Promise<Response> => {
    if (request.method !== "POST") return notFound();
    const path = new URL(request.url).pathname.replace(/\/+$/, "");
    if (path.endsWith("/webhook")) return handleWebhook(request, deps);
    if (path.endsWith("/worker")) {
      const provided = request.headers.get("x-eva-internal-secret") ?? "";
      if (!deps.workerSecret || !sameSecret(provided, deps.workerSecret)) return notFound();
      const client = deps.client();
      if (!client) return unavailable();
      try {
        return json(200, await runPixWorker(client, deps.providers, deps.log));
      } catch {
        return unavailable();
      }
    }
    return notFound();
  };
}
