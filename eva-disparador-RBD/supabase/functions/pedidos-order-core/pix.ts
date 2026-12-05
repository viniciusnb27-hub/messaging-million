import {
  parseChargeRouteSnapshot,
  resolveChargeRoute,
} from "../_shared/payments/charge-routing.ts";
import { parsePixAccountSecret, type PixProviderFactory } from "../_shared/pedidos-pix/provider.ts";

// POST /pix: gera o Pix depois do commit do pedido. O valor sai do banco, a rota sai de
// resolveChargeRoute com a loja no papel de empresa, e o banco confere a rota antes de gravar.
// Falha aqui nunca derruba o pedido: ele continua esperando e expira sozinho.
// O CPF vem no corpo, vai ao gateway e não é gravado nem logado.

export type PixRpc = {
  rpc: (
    fn: string,
    args: Record<string, unknown>,
  ) => PromiseLike<{ data: unknown; error: { message?: string; code?: string } | null }>;
};

export class PixError extends Error {
  constructor(readonly code: string) {
    super(code);
    this.name = "PixError";
  }
}

const isRecord = (value: unknown): value is Record<string, unknown> =>
  typeof value === "object" && value !== null && !Array.isArray(value);

const MP_CODE = /^MP-[A-Z]+-[1-5][0-9]{2}-[A-Z_]+$/;

async function call(client: PixRpc, fn: string, args: Record<string, unknown>): Promise<unknown> {
  const { data, error } = await client.rpc(fn, args);
  if (error) {
    const message = typeof error.message === "string" ? error.message : "";
    throw new PixError(MP_CODE.test(message) ? message : "MP-PAY-503-UNAVAILABLE");
  }
  return data;
}

/** Dígitos verificadores do CPF. CNPJ fica para o gateway conferir. */
export function validConsumerDocument(value: unknown): value is string {
  if (typeof value !== "string") return false;
  if (/^\d{14}$/.test(value)) return true;
  if (!/^\d{11}$/.test(value) || /^(\d)\1{10}$/.test(value)) return false;
  const digit = (length: number) => {
    let sum = 0;
    for (let i = 0; i < length; i += 1) sum += Number(value[i]) * (length + 1 - i);
    return ((sum * 10) % 11) % 10;
  };
  return digit(9) === Number(value[9]) && digit(10) === Number(value[10]);
}

const dueDateOf = (now: number) => new Date(now + 24 * 60 * 60 * 1000).toISOString().slice(0, 10);

export async function openConsumerPix(deps: {
  client: PixRpc;
  providers: PixProviderFactory;
  token: string;
  document: string;
  now: number;
  log: (event: Record<string, unknown>) => void;
}): Promise<unknown> {
  const { client, token } = deps;
  const status = () => call(client, "mobipedidos_pix_status", { p_tracking_token: token });

  const context = await call(client, "mobipedidos_pix_context", { p_tracking_token: token });
  if (!isRecord(context)) throw new PixError("MP-PAY-503-UNAVAILABLE");
  if (context.order_status !== "awaiting_payment") return status();

  const snapshot = parseChargeRouteSnapshot(context.route_inputs);
  const restaurantId = context.restaurant_id;
  const environment = context.environment;
  if (
    !snapshot ||
    typeof restaurantId !== "string" ||
    (environment !== "sandbox" && environment !== "production")
  )
    throw new PixError("MP-PAY-422-PIX_UNAVAILABLE");

  // Cada conta da loja tem webhook próprio: a conta ativa é sempre a atendida.
  const active = snapshot.accounts.find((account) => account.status === "active");
  const decision = resolveChargeRoute({
    ...snapshot,
    sellerEmpresaId: restaurantId,
    environment,
    defaultAccountRef: () => null,
    servedConnection: active ? { empresaId: restaurantId, accountRef: active.accountRef } : null,
  });
  if (decision.kind !== "routed") {
    deps.log({ event: "pedidos_pix.route_refused", reason: decision.code });
    throw new PixError("MP-PAY-422-PIX_UNAVAILABLE");
  }

  const open = await call(client, "mobipedidos_pix_charge_open", {
    p_tracking_token: token,
    p_route: decision.route,
  });
  if (!isRecord(open) || typeof open.charge_id !== "string") {
    throw new PixError("MP-PAY-503-UNAVAILABLE");
  }
  // Já despachada ou em despacho por outra chamada: nenhuma chamada nova ao gateway.
  if (open.frozen === true || open.dispatching === true) return status();

  const secret = parsePixAccountSecret(
    await call(client, "mobipedidos_pix_charge_secret", { p_charge_id: open.charge_id }),
  );
  const provider = secret ? deps.providers(secret) : null;
  if (!secret || !provider) throw new PixError("MP-PAY-422-PIX_UNAVAILABLE");

  let created;
  try {
    created = await provider.createPix({
      idempotencyKey: open.charge_id,
      externalReference: String(open.external_reference),
      amountCents: BigInt(String(open.amount_cents)),
      dueDate: dueDateOf(deps.now),
      description: `Pedido ${String(context.order_number)}`,
      customer: { name: String(context.customer_name), document: deps.document },
      accountRef: secret.accountRef,
    });
  } catch (error) {
    deps.log({
      event: "pedidos_pix.gateway_failed",
      gateway: secret.gateway,
      code: (error as { code?: unknown } | null)?.code ?? "unknown",
    });
    // Sem isso o consumidor espera a concessão vencer para tentar de novo.
    await call(client, "mobipedidos_pix_charge_dispatch_release", {
      p_charge_id: open.charge_id,
      p_dispatch_token: open.dispatch_token,
    }).catch(() => undefined);
    throw new PixError("MP-PAY-502-GATEWAY");
  }

  try {
    await call(client, "mobipedidos_pix_charge_record", {
      p_charge_id: open.charge_id,
      p_provider_charge_id: created.providerChargeId,
      p_provider_customer_id: created.providerCustomerId,
      p_amount_cents: Number(created.amountCents),
      p_pix_payload: created.copyPaste,
      p_pix_image: created.qrImageBase64,
    });
  } catch (error) {
    if (!(error instanceof PixError) || error.code !== "MP-PAY-409-CHARGE") throw error;
    // Outra chamada gravou uma cobrança diferente: esta ficou órfã e nunca foi mostrada ao consumidor.
    try {
      await provider.cancel(created.providerChargeId, `orphan:${open.charge_id}`);
    } catch {
      deps.log({ event: "pedidos_pix.orphan_cancel_failed", gateway: secret.gateway });
    }
  }
  return status();
}
