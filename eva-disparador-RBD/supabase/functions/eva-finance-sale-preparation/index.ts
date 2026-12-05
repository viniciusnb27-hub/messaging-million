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
import { buildFinanceSalePreparationRpc } from "../_shared/finance-sale-preparation-command.ts";

const prepareInput = z
  .object({
    leadId: z.string().uuid(),
    conversationId: z.string().uuid(),
    offerId: z.string().uuid(),
    expectedApprovalVersion: z.string().min(1).max(120),
    offerMessageId: z.string().uuid(),
    acceptanceMessageId: z.string().uuid(),
    identityMessageId: z.string().uuid(),
    dueDate: z.string().regex(/^\d{4}-\d{2}-\d{2}$/),
    idempotencyKey: z.string().min(1).max(255),
    reason: z.string().trim().min(1).max(1000),
    acceptanceVerified: z.literal(true),
    identityVerified: z.literal(true),
    customer: z
      .object({
        personKind: z.enum(["person", "company"]),
        legalName: z.string().trim().min(1).max(200),
        document: z.string().regex(/^(?:\d{11}|\d{14})$/),
        email: z.string().trim().email().max(320),
        phone: z.string().regex(/^\d{10,15}$/),
      })
      .strict(),
  })
  .strict();

const schema = z.discriminatedUnion("action", [
  z
    .object({ action: z.literal("prepare"), empresa_id: z.string().uuid(), input: prepareInput })
    .strict(),
  z
    .object({
      action: z.literal("bind"),
      empresa_id: z.string().uuid(),
      offer_id: z.string().uuid(),
      product_id: z.string().uuid(),
      source: z.string().trim().min(1).max(512),
      version: z.string().trim().min(1).max(120),
      valid_from: z.string().datetime({ offset: true }),
      valid_until: z.string().datetime({ offset: true }),
      idempotency_key: z.string().min(1).max(255),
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
    const command = buildFinanceSalePreparationRpc(actor.id, input);
    const { data, error } = await createServiceClient().rpc(command.name, command.args);
    if (error) {
      const code =
        typeof error.message === "string" && /^sale_[a-z_]+$/.test(error.message)
          ? error.message
          : "sale_preparation_rejected";
      throw new HttpError(
        error.code === "42501" ? 403 : 422,
        code,
        "Preparação não autorizada ou evidências incompletas. Confira oferta, identidade e aceite.",
      );
    }
    return jsonResponse(request, 200, { data, externalEffects: false });
  } catch (error) {
    return errorResponse(request, error);
  }
});
