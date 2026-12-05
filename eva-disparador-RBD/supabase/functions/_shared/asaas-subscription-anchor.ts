import { failureLogger, prefixedReason } from "./failure-log.ts";
import type { AsaasSubscriptionMoveResult } from "./finance-patient-subscription.ts";

const fail = failureLogger("asaas-subscription-anchor");

type Service = {
  rpc(
    name: string,
    parameters: Record<string, unknown>,
  ): PromiseLike<{ data: unknown; error: unknown }>;
};

type AnchorTask = {
  subscriptionId: string;
  providerSubscriptionId: string;
  providerCustomerId: string;
  externalReference: string;
  nextDueDate: string;
};

export type AsaasSubscriptionAnchorReceipt = {
  claimed: number;
  applied: number;
  retry: number;
  manual: number;
  externalEffects: boolean;
};

function anchorTask(value: unknown): AnchorTask | null {
  if (!value || typeof value !== "object" || Array.isArray(value)) return null;
  const row = value as Record<string, unknown>;
  const { subscriptionId, providerSubscriptionId, providerCustomerId, externalReference } = row;
  const { nextDueDate } = row;
  if (
    typeof subscriptionId !== "string" ||
    typeof providerSubscriptionId !== "string" ||
    typeof providerCustomerId !== "string" ||
    typeof externalReference !== "string" ||
    typeof nextDueDate !== "string"
  )
    return null;
  return {
    subscriptionId,
    providerSubscriptionId,
    providerCustomerId,
    externalReference,
    nextDueDate,
  };
}

/**
 * Moves the Asaas nextDueDate of subscriptions anchored on the first payment
 * (migration 20261109110004). Null when there is nothing to do, so the run
 * receipt is the one without this step: flag off, permit off or an empty queue.
 * The claim RPC answers empty with eva.cobranca_ancora_pagamento off.
 */
export async function runAsaasSubscriptionAnchors(input: {
  service: Service;
  effectsEnabled: boolean;
  empresaId: string;
  accountRef: string | null;
  token: () => Promise<string | null>;
  move: (task: {
    token: string;
    subscriptionId: string;
    customerId: string;
    externalReference: string;
    nextDueDate: string;
  }) => Promise<AsaasSubscriptionMoveResult>;
}): Promise<AsaasSubscriptionAnchorReceipt | null> {
  if (!input.effectsEnabled || !input.accountRef) return null;
  const { data, error } = await input.service.rpc("eva_patient_plan_subscription_anchor_claim", {
    p_empresa_id: input.empresaId,
    p_account_ref: input.accountRef,
    p_limit: 10,
  });
  if (error || !Array.isArray(data)) {
    fail(
      "asaas_subscription_anchor_claim_failed",
      error ? prefixedReason("rpc_error", error) : "rpc_receipt_invalid",
      {
        message:
          "Não consegui ler a fila de assinaturas a reancorar no banco. Nada foi enviado ao Asaas; a próxima rodada tenta de novo.",
      },
    );
    throw new Error("asaas_subscription_anchor_unavailable");
  }
  if (!data.length) return null;
  const token = await input.token();
  const receipt: AsaasSubscriptionAnchorReceipt = {
    claimed: data.length,
    applied: 0,
    retry: 0,
    manual: 0,
    externalEffects: false,
  };
  for (const value of data) {
    const task = anchorTask(value);
    if (!task) {
      fail("asaas_subscription_anchor_task_invalid", "claim_row_invalid", {
        message:
          "Um pedido da fila de reancoragem veio incompleto do banco, então não chamei o Asaas para ele. A próxima rodada tenta de novo.",
      });
      receipt.retry += 1;
      continue;
    }
    const result: AsaasSubscriptionMoveResult = token
      ? await input.move({
          token,
          subscriptionId: task.providerSubscriptionId,
          customerId: task.providerCustomerId,
          externalReference: task.externalReference,
          nextDueDate: task.nextDueDate,
        })
      : { outcome: "RETRY", code: "token_unavailable", attempted: false };
    if (result.attempted) receipt.externalEffects = true;
    const finished = await input.service.rpc("eva_patient_plan_subscription_anchor_finish", {
      p_subscription_id: task.subscriptionId,
      p_outcome: result.outcome,
      p_code: result.code,
    });
    if (finished.error)
      fail("asaas_subscription_anchor_finish_failed", prefixedReason("rpc_error", finished.error), {
        message:
          "O Asaas respondeu, mas não consegui gravar o resultado da reancoragem no banco. O pedido segue na fila e será repetido; repetir a mesma data não muda nada no Asaas.",
      });
    if (result.outcome === "APPLIED") receipt.applied += 1;
    else if (result.outcome === "MANUAL") receipt.manual += 1;
    else receipt.retry += 1;
  }
  return receipt;
}
