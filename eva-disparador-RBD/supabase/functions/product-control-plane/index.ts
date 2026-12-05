import {
  HttpError,
  createServiceClient,
  logEvent,
  readValidatedJson,
  requireInternalOrServiceRoleRequest,
  requirePost,
  z,
} from "../_shared/request-security.ts";
import {
  CARDAPIO_PRODUCT_CODE,
  ProductControlPlaneError,
  executeProductControlRequest,
  isAllowedCardapioRedirect,
  isProductControlPlaneEnabled,
  type ProductControlPlaneRequest,
} from "./core.ts";

const identifier = z.string().uuid();
const opaqueToken = z
  .string()
  .min(43)
  .max(256)
  .regex(/^[A-Za-z0-9_-]+$/);
const idempotencyKey = z
  .string()
  .min(16)
  .max(128)
  .regex(/^[A-Za-z0-9._:-]+$/);
const redirectUri = z.string().url().max(512).refine(isAllowedCardapioRedirect);

const requestSchema = z.discriminatedUnion("action", [
  z
    .object({
      action: z.literal("entitlement.get"),
      productCode: z.literal(CARDAPIO_PRODUCT_CODE),
      tenantId: identifier,
      correlationId: identifier,
    })
    .strict(),
  z
    .object({
      action: z.literal("provision"),
      productCode: z.literal(CARDAPIO_PRODUCT_CODE),
      tenantId: identifier,
      idempotencyKey,
      correlationId: identifier,
    })
    .strict(),
  z
    .object({
      action: z.literal("sso.issue"),
      productCode: z.literal(CARDAPIO_PRODUCT_CODE),
      tenantId: identifier,
      subjectId: identifier,
      redirectUri,
      correlationId: identifier,
    })
    .strict(),
  z
    .object({
      action: z.literal("sso.consume"),
      productCode: z.literal(CARDAPIO_PRODUCT_CODE),
      handoffToken: opaqueToken,
      correlationId: identifier,
    })
    .strict(),
]);

function privateJson(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": "no-store",
      "X-Content-Type-Options": "nosniff",
    },
  });
}

function privateError(error: unknown): Response {
  if (error instanceof HttpError || error instanceof ProductControlPlaneError) {
    return privateJson(error.status, { error: { code: error.code, message: error.message } });
  }
  return privateJson(500, {
    error: { code: "internal_error", message: "Ocorreu um erro interno." },
  });
}

function enabled(): boolean {
  return isProductControlPlaneEnabled(
    Deno.env.get("EVA_PRODUCT_CONTROL_PLANE_MODE"),
    Deno.env.get("EVA_CARDAPIO_DIGITAL_ENABLED"),
  );
}

Deno.serve(async (request) => {
  try {
    requirePost(request);
    if (!enabled()) {
      throw new HttpError(503, "product_control_disabled", "Controle de produto indisponível.");
    }
    await requireInternalOrServiceRoleRequest(request);
    const payload = await readValidatedJson<ProductControlPlaneRequest>(request, requestSchema);
    const result = await executeProductControlRequest(createServiceClient(), payload);
    logEvent("product_control_plane_completed", {
      action: payload.action,
      product_code: payload.productCode,
      correlation_id: payload.correlationId,
    });
    return privateJson(200, result);
  } catch (error) {
    logEvent("product_control_plane_failed", {
      error_type: error instanceof Error ? error.name : typeof error,
    });
    return privateError(error);
  }
});
