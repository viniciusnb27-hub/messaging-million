import {
  HttpError,
  createServiceClient,
  errorResponse,
  handlePreflight,
  jsonResponse,
  logEvent,
  readValidatedJson,
  requireEmpresaCapability,
  requirePost,
  requireUser,
  z,
} from "../_shared/request-security.ts";
import {
  ProductSsoHandoffError,
  issueProductSsoHandoff,
  isProductSsoHandoffEnabled,
} from "./core.ts";

const requestSchema = z.object({ empresaId: z.string().uuid() }).strict();
const MOBIPEDIDOS_LAUNCH_CAPABILITY = "product.mobipedidos.launch";

function enabled(): boolean {
  return isProductSsoHandoffEnabled(
    Deno.env.get("EVA_PRODUCT_CONTROL_PLANE_MODE"),
    Deno.env.get("EVA_CARDAPIO_DIGITAL_ENABLED"),
  );
}

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;

  try {
    requirePost(request);
    if (!enabled()) {
      throw new HttpError(503, "product_sso_disabled", "Produto indisponível.");
    }
    const body = await readValidatedJson(request, requestSchema);
    const user = await requireUser(request);

    // The browser selects a company context explicitly. Capability checking
    // uses the caller JWT; the broker repeats membership/access checks before
    // issuing the token under its narrowly scoped service authority.
    await requireEmpresaCapability(request, body.empresaId, MOBIPEDIDOS_LAUNCH_CAPABILITY);
    const broker = createServiceClient();
    const result = await issueProductSsoHandoff(
      { rpc: broker.rpc.bind(broker) },
      { empresaId: body.empresaId, userId: user.id },
    );

    logEvent("product_sso_handoff_issued", {
      product_code: "CARDAPIO_DIGITAL",
      empresa_id: body.empresaId,
    });
    return jsonResponse(request, 200, result);
  } catch (error) {
    logEvent("product_sso_handoff_failed", {
      error_type: error instanceof Error ? error.name : typeof error,
    });
    return errorResponse(request, error);
  }
});
