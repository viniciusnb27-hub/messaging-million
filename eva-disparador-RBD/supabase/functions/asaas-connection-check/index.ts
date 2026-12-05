import { asaasRuntimeToken } from "../_shared/asaas-runtime-token.ts";
import {
  createServiceClient,
  createUserClient,
  errorResponse,
  handlePreflight,
  HttpError,
  jsonResponse,
  readValidatedJson,
  requirePost,
  requireUser,
  z,
  fetchWithTimeout,
} from "../_shared/request-security.ts";
import { asaasApiBaseUrl } from "../_shared/asaas-environment.ts";

const schema = z.object({ empresa_id: z.string().uuid() }).strict();

function result(request: Request, ok: boolean, status: number) {
  return jsonResponse(request, ok ? 200 : 424, {
    ok,
    provider: "asaas",
    status,
    checkedAt: new Date().toISOString(),
    externalEffects: false,
  });
}

/**
 * An operator-only, read-only credential verification. It never parses or
 * returns the provider payload, account identity, token, balance, customer,
 * invoice, or any payment data.
 */
Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;

  try {
    requirePost(request);
    const user = await requireUser(request);
    const input = await readValidatedJson(request, schema);
    const userClient = createUserClient(request);
    const service = createServiceClient();

    const { data: financeAccess, error: financeAccessError } = await userClient
      .rpc("eva_finance_my_access", { p_empresa_id: input.empresa_id })
      .maybeSingle();
    if (
      financeAccessError ||
      (financeAccess as { can_govern?: unknown } | null)?.can_govern !== true
    ) {
      throw new HttpError(
        403,
        "finance_governance_required",
        "Governança financeira C-Level obrigatória.",
      );
    }

    const { data: limit, error: limitError } = await service.rpc(
      "consume_public_simulator_rate_limit",
      {
        p_rate_key: `authenticated:asaas-connection-check:${user.id}`,
        p_limit: 3,
        p_window_seconds: 3600,
      },
    );
    if (limitError || (limit !== true && limit !== "true")) {
      throw new HttpError(429, "connection_check_rate_limited", "Limite de verificações atingido.");
    }

    const { data: mode, error: modeError } = await service
      .from("eva_finance_settings")
      .select("gateway_provider,gateway_mode")
      .eq("empresa_id", input.empresa_id)
      .maybeSingle();
    if (modeError || mode?.gateway_provider !== "asaas" || mode.gateway_mode !== "live") {
      throw new HttpError(
        409,
        "asaas_production_not_enabled",
        "Asaas em produção ainda não está configurado.",
      );
    }

    const { data: token, error: tokenError } = await asaasRuntimeToken(service);
    if (tokenError || typeof token !== "string" || !token.trim()) {
      throw new HttpError(409, "asaas_credential_unavailable", "Credencial Asaas indisponível.");
    }

    const accountUrl = `${asaasApiBaseUrl()}/myAccount`;
    let providerResponse: Response;
    try {
      providerResponse = await fetchWithTimeout(
        accountUrl,
        {
          method: "GET",
          headers: { accept: "application/json", access_token: token.trim() },
        },
        10_000,
      );
    } catch {
      return result(request, false, 503);
    }
    return result(request, providerResponse.ok, providerResponse.status);
  } catch (error) {
    return errorResponse(request, error);
  }
});
