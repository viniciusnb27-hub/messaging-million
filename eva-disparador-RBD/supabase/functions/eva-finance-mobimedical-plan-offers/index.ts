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
import {
  buildMobimedicalPatientCatalogCommand,
  MOBIMEDICAL_PRODUCT_ID,
} from "../_shared/mobimedical-patient-catalog-command.ts";

const base = z
  .object({
    empresa_id: z.string().uuid(),
    offer_id: z.string().uuid().nullable().optional(),
    idempotency_key: z.string().trim().min(1).max(255),
    reason: z.string().trim().min(1).max(1000),
  })
  .strict();
const schema = z.discriminatedUnion("action", [
  z.object({ action: z.literal("snapshot"), empresa_id: z.string().uuid() }).strict(),
  base.extend({
    action: z.literal("upsert"),
    name: z.string().trim().min(1).max(200),
    amount_cents: z.number().int().positive(),
    billing_interval: z.enum(["monthly", "annual", "one_time"]),
  }),
  base.extend({ action: z.literal("pause"), offer_id: z.string().uuid() }),
  base.extend({
    action: z.literal("activate"),
    offer_id: z.string().uuid(),
    version: z.string().trim().min(1).max(120),
  }),
  z
    .object({
      action: z.literal("approve_patient_catalog"),
      empresa_id: z.string().uuid(),
      offer_id: z.string().uuid(),
      plan_code: z.enum([
        "INDIVIDUAL",
        "DUAL",
        "FAMILY",
        "COMPANY_1",
        "COMPANY_2",
        "COMPANY_3",
        "COMPANY_4",
      ]),
      idempotency_key: z.string().trim().min(1).max(255),
      reason: z.string().trim().min(1).max(1000),
    })
    .strict(),
]);

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  try {
    requirePost(request);
    const actor = await requireUser(request);
    const input = await readValidatedJson(request, schema);
    const service = createServiceClient();
    if (input.action === "approve_patient_catalog") {
      const admin = service as any;
      const { data: product, error: productError } = await admin
        .from("eva_products")
        .select("id,code,status,sales_enabled")
        .eq("id", MOBIMEDICAL_PRODUCT_ID)
        .maybeSingle();
      if (
        productError ||
        !product ||
        product.id !== MOBIMEDICAL_PRODUCT_ID ||
        product.code !== "MOBIMEDICAL" ||
        product.status !== "active" ||
        product.sales_enabled !== true
      )
        throw new HttpError(
          422,
          "patient_catalog_product_unavailable",
          "Produto clínico indisponível.",
        );
      const { data: offer, error: offerError } = await admin
        .from("eva_finance_offers")
        .select(
          "id,empresa_id,amount_cents,billing_interval,active,legacy_id,legacy_source,sale_product_id,sale_approval",
        )
        .eq("id", input.offer_id)
        .eq("empresa_id", input.empresa_id)
        .maybeSingle();
      if (offerError || !offer)
        throw new HttpError(
          422,
          "patient_catalog_offer_unavailable",
          "Oferta indisponível para aprovação.",
        );
      const command = buildMobimedicalPatientCatalogCommand(actor.id, input, offer);
      const { data, error } = await service.rpc(command.name, command.args);
      if (error)
        throw new HttpError(
          403,
          "patient_catalog_approval_denied",
          "Aprovação do catálogo clínico não autorizada ou oferta sem vínculo válido.",
        );
      return jsonResponse(request, 200, { ok: true, result: data, externalEffects: false });
    }
    const args =
      input.action === "snapshot"
        ? { p_empresa_id: input.empresa_id, p_actor_user_id: actor.id }
        : input.action === "upsert"
          ? {
              p_empresa_id: input.empresa_id,
              p_actor_user_id: actor.id,
              p_offer_id: input.offer_id ?? null,
              p_name: input.name,
              p_amount_cents: input.amount_cents,
              p_interval: input.billing_interval,
              p_idempotency_key: input.idempotency_key,
              p_reason: input.reason,
            }
          : input.action === "pause"
            ? {
                p_empresa_id: input.empresa_id,
                p_actor_user_id: actor.id,
                p_offer_id: input.offer_id,
                p_idempotency_key: input.idempotency_key,
                p_reason: input.reason,
              }
            : {
                p_empresa_id: input.empresa_id,
                p_actor_user_id: actor.id,
                p_offer_id: input.offer_id,
                p_version: input.version,
                p_idempotency_key: input.idempotency_key,
                p_reason: input.reason,
              };
    const rpc =
      input.action === "snapshot"
        ? "eva_finance_mobimedical_offer_snapshot"
        : input.action === "upsert"
          ? "eva_finance_mobimedical_offer_upsert"
          : input.action === "pause"
            ? "eva_finance_mobimedical_offer_pause"
            : "eva_finance_mobimedical_offer_activate";
    const { data, error } = await service.rpc(rpc, args);
    if (error)
      throw new HttpError(
        403,
        "mobimedical_plan_command_denied",
        "Comando de plano não autorizado.",
      );
    return jsonResponse(request, 200, { ok: true, result: data, externalEffects: false });
  } catch (error) {
    return errorResponse(request, error);
  }
});
