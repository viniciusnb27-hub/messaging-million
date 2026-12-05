import type { PaymentMethod } from "./payment-provider.ts";
import {
  ChargeProviderRefusedError,
  isProviderBlocked,
  type OneOffChargeInput,
  type SubscriptionChargeProvider,
} from "./subscription-charge-provider.ts";

// Cobrança avulsa em provedor sem idempotência: a linha em private.eva_gateway_charges é a única
// trava contra cobrar duas vezes. Reserva antes do envio, um envio por referência, e nunca repete.
//
// - resposta firme: OPEN (o worker de sincronização passa a acompanhar) ou FAILED;
// - timeout, conexão perdida ou resposta ilegível: REVIEW, com alerta cobranca_travada. Não há busca
//   por referência na API: só uma pessoa, olhando o painel do provedor, sabe se a cobrança existe;
// - o resultado não chegou ao banco: a linha fica DISPATCHING e o worker a passa para REVIEW.
//
// O documento e o nome do pagador nunca vão para o banco por aqui.

type RpcResult = { data: unknown; error: unknown };

export type GatewayChargeService = {
  rpc(name: string, args: Record<string, unknown>): PromiseLike<RpcResult>;
};

export type GatewayChargeStatus =
  | "DISABLED"
  | "CONFLICT"
  | "DISPATCHING"
  | "OPEN"
  | "REVIEW"
  | "FAILED"
  | "PAID"
  | "CANCELLED"
  | "EXPIRED";

export type GatewayChargeReservation =
  | { status: "RESERVED"; chargeId: string }
  | { status: GatewayChargeStatus; chargeId: string | null; paymentUrl: string | null };

export type GatewayChargeFinish =
  | { chargeId: string; outcome: "OPEN"; externalChargeId: string; paymentUrl: string | null }
  | { chargeId: string; outcome: "FAILED" | "UNCERTAIN" };

export type GatewayChargeStore = {
  reserve(input: {
    billingAccountId: string;
    externalReference: string;
    amountCents: number;
    dueDate: string;
    method: PaymentMethod;
  }): Promise<GatewayChargeReservation>;
  finish(input: GatewayChargeFinish): Promise<void>;
};

export type GatewayChargeResult = {
  status: GatewayChargeStatus;
  chargeId: string | null;
  paymentUrl: string | null;
  pixCopyPaste: string | null;
  boletoBarcode: string | null;
};

const result = (
  status: GatewayChargeStatus,
  chargeId: string | null,
  paymentUrl: string | null = null,
): GatewayChargeResult => ({
  status,
  chargeId,
  paymentUrl,
  pixCopyPaste: null,
  boletoBarcode: null,
});

export async function issueGatewayCharge(
  io: { store: GatewayChargeStore; provider: Pick<SubscriptionChargeProvider, "chargeOnce"> },
  input: OneOffChargeInput & { billingAccountId: string },
): Promise<GatewayChargeResult> {
  const { billingAccountId, ...charge } = input;
  if (!io.provider.chargeOnce) return result("DISABLED", null);
  const reservation = await io.store.reserve({
    billingAccountId,
    externalReference: charge.externalReference,
    amountCents: charge.amountCents,
    dueDate: charge.dueDate,
    method: charge.method ?? "PIX",
  });
  if (reservation.status !== "RESERVED")
    return result(reservation.status, reservation.chargeId, reservation.paymentUrl);

  const { chargeId } = reservation;
  let finish: GatewayChargeFinish;
  let outcome: GatewayChargeResult;
  try {
    const receipt = await io.provider.chargeOnce(charge);
    finish = {
      chargeId,
      outcome: "OPEN",
      externalChargeId: receipt.chargeId,
      paymentUrl: receipt.paymentUrl,
    };
    outcome = {
      status: "OPEN",
      chargeId,
      paymentUrl: receipt.paymentUrl,
      pixCopyPaste: receipt.pixCopyPaste,
      boletoBarcode: receipt.boletoBarcode,
    };
  } catch (error) {
    const refused = error instanceof ChargeProviderRefusedError || isProviderBlocked(error);
    finish = { chargeId, outcome: refused ? "FAILED" : "UNCERTAIN" };
    outcome = result(refused ? "FAILED" : "REVIEW", chargeId);
  }
  try {
    await io.store.finish(finish);
  } catch {
    // Sem registro não há certeza de nada: quem chama vê REVIEW e a linha nunca libera outro envio.
    return result("REVIEW", chargeId);
  }
  return outcome;
}

const isRecord = (value: unknown): value is Record<string, unknown> =>
  typeof value === "object" && value !== null && !Array.isArray(value);

const statuses = new Set<unknown>([
  "DISABLED",
  "CONFLICT",
  "DISPATCHING",
  "OPEN",
  "REVIEW",
  "FAILED",
  "PAID",
  "CANCELLED",
  "EXPIRED",
]);

/** Adaptador de dados: só aqui a emissão fala com o banco. */
export function createGatewayChargeStore(service: GatewayChargeService): GatewayChargeStore {
  return {
    async reserve({ billingAccountId, ...input }) {
      const { data, error } = await service.rpc("eva_gateway_charge_reserve", {
        p_billing_account_id: billingAccountId,
        p_input: input,
      });
      if (error || !isRecord(data)) throw new Error("gateway_charge_reserve_unavailable");
      const chargeId = typeof data.chargeId === "string" ? data.chargeId : null;
      if (data.status === "RESERVED" && chargeId) return { status: "RESERVED", chargeId };
      if (!statuses.has(data.status)) throw new Error("gateway_charge_reserve_unavailable");
      return {
        status: data.status as GatewayChargeStatus,
        chargeId,
        paymentUrl: typeof data.paymentUrl === "string" ? data.paymentUrl : null,
      };
    },
    async finish({ chargeId, outcome, ...receipt }) {
      const { error } = await service.rpc("eva_gateway_charge_finish", {
        p_charge_id: chargeId,
        p_outcome: outcome,
        p_input: receipt,
      });
      if (error) throw new Error("gateway_charge_finish_unavailable");
    },
  };
}
