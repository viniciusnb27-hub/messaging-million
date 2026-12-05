import { resolveConfiguredAsaasConnection } from "../_shared/asaas-webhook-auth.ts";
import {
  createServiceClient,
  errorResponse,
  handlePreflight,
  HttpError,
  jsonResponse,
  readValidatedJson,
  requirePost,
  requireUser,
  z,
} from "../_shared/request-security.ts";

const schema = z
  .object({
    empresa_id: z.string().uuid(),
    account_ref: z.string().min(1).max(255),
    provider_payment_id: z.string().min(1).max(255),
    contract_id: z.string().uuid(),
    installment_id: z.string().uuid(),
    product_id: z.string().uuid(),
    beneficiary_client_id: z.string().uuid(),
    entitlement_type: z.string().min(1).max(80),
    expected_amount_cents: z.number().int().positive(),
    external_reference: z.string().min(1).max(255).nullable(),
    remaining_uses: z.number().int().nonnegative().nullable(),
    valid_until: z.string().datetime().nullable(),
    idempotency_key: z.string().min(1).max(255),
    reason: z.string().min(1).max(1000),
  })
  .strict();

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  try {
    requirePost(request);
    const actor = await requireUser(request);
    const input = await readValidatedJson(request, schema);
    if (!resolveConfiguredAsaasConnection(input.empresa_id, input.account_ref))
      throw new HttpError(
        403,
        "asaas_account_not_configured",
        "Conta Asaas não autorizada para esta empresa.",
      );
    const { data, error } = await createServiceClient().rpc(
      "eva_finance_register_asaas_payment_correlation",
      {
        p_empresa_id: input.empresa_id,
        p_account_ref: input.account_ref,
        p_provider_payment_id: input.provider_payment_id,
        p_contract_id: input.contract_id,
        p_installment_id: input.installment_id,
        p_product_id: input.product_id,
        p_beneficiary_client_id: input.beneficiary_client_id,
        p_entitlement_type: input.entitlement_type,
        p_expected_amount_cents: input.expected_amount_cents,
        p_external_reference: input.external_reference,
        p_remaining_uses: input.remaining_uses,
        p_valid_until: input.valid_until,
        p_idempotency_key: input.idempotency_key,
        p_reason: input.reason,
        p_actor_user_id: actor.id,
      },
    );
    if (error)
      throw new HttpError(403, "asaas_correlation_denied", "Correlação financeira não autorizada.");
    return jsonResponse(request, 200, { data, externalEffects: false });
  } catch (error) {
    return errorResponse(request, error);
  }
});
