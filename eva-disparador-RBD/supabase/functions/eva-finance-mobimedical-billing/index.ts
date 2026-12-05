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
    enabled: z.boolean(),
    acknowledge_live_sales: z.literal(true).optional(),
    idempotency_key: z.string().min(1).max(255),
    reason: z.string().trim().min(1).max(1000),
  })
  .strict();

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  try {
    requirePost(request);
    const actor = await requireUser(request);
    const input = await readValidatedJson(request, schema);
    if (input.enabled && input.acknowledge_live_sales !== true)
      throw new HttpError(
        422,
        "billing_activation_ack_required",
        "Confirme a ativação de vendas reais.",
      );
    const { data, error } = await createServiceClient().rpc("eva_mobimedical_billing_set", {
      p_empresa_id: input.empresa_id,
      p_actor_user_id: actor.id,
      p_enabled: input.enabled,
      p_acknowledge_live_sales: input.acknowledge_live_sales === true,
      p_idempotency_key: input.idempotency_key,
      p_reason: input.reason,
    });
    if (error || !data || typeof data !== "object")
      throw new HttpError(
        error?.code === "42501" ? 403 : 422,
        "billing_activation_denied",
        "Ativação de billing não autorizada.",
      );
    return jsonResponse(request, 200, { data, externalEffects: false });
  } catch (error) {
    return errorResponse(request, error);
  }
});
