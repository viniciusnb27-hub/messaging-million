export type FinanceSalePreparationRequest =
  | { action: "prepare"; empresa_id: string; input: Record<string, unknown> }
  | {
      action: "bind";
      empresa_id: string;
      offer_id: string;
      product_id: string;
      source: string;
      version: string;
      valid_from: string;
      valid_until: string;
      idempotency_key: string;
      reason: string;
    };

/** The authenticated actor is a separate argument and never copied from input. */
export function buildFinanceSalePreparationRpc(
  actorId: string,
  input: FinanceSalePreparationRequest,
) {
  if (!actorId) throw new Error("sale_actor_required");
  if (input.action === "prepare") {
    return {
      name: "eva_finance_prepare_accepted_sale",
      args: { p_empresa_id: input.empresa_id, p_actor_user_id: actorId, p_input: input.input },
    };
  }
  return {
    name: "eva_finance_approve_offer_sale_binding",
    args: {
      p_empresa_id: input.empresa_id,
      p_actor_user_id: actorId,
      p_offer_id: input.offer_id,
      p_product_id: input.product_id,
      p_source: input.source,
      p_version: input.version,
      p_valid_from: input.valid_from,
      p_valid_until: input.valid_until,
      p_idempotency_key: input.idempotency_key,
      p_reason: input.reason,
    },
  };
}
