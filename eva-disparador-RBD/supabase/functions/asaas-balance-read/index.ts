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
} from "../_shared/request-security.ts";
import { asaasApiBaseUrl } from "../_shared/asaas-environment.ts";
import { resolveSingleProductionAsaasConnection } from "../_shared/asaas-webhook-auth.ts";

const schema = z.object({ empresa_id: z.string().uuid() }).strict();

function toCents(value: unknown) {
  if (typeof value !== "number" || !Number.isFinite(value)) return null;
  const cents = Math.round(value * 100);
  return Number.isSafeInteger(cents) ? cents : null;
}

/**
 * Reads only the current balance from the configured live Asaas account. The
 * credential and the provider response stay server-side; the browser gets a
 * deliberately narrow, currency-normalized financial DTO.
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
        p_rate_key: `authenticated:asaas-balance-read:${user.id}`,
        p_limit: 30,
        p_window_seconds: 3600,
      },
    );
    if (limitError || (limit !== true && limit !== "true")) {
      throw new HttpError(
        429,
        "balance_read_rate_limited",
        "Limite de consultas de saldo atingido.",
      );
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

    let accountBound = false;
    try {
      accountBound = Boolean(resolveSingleProductionAsaasConnection(input.empresa_id));
    } catch {
      // Missing/malformed operator mapping is not a reason to use a global
      // credential against an arbitrary tenant selected by the browser.
    }
    if (!accountBound) {
      throw new HttpError(
        409,
        "asaas_account_scope_unverified",
        "Conta Asaas da operação ainda não verificada.",
      );
    }

    const { data: token, error: tokenError } = await asaasRuntimeToken(service);
    if (tokenError || typeof token !== "string" || !token.trim()) {
      throw new HttpError(409, "asaas_credential_unavailable", "Credencial Asaas indisponível.");
    }

    const balanceUrl = `${asaasApiBaseUrl()}/finance/balance`;
    let providerResponse: Response;
    try {
      providerResponse = await fetch(balanceUrl, {
        method: "GET",
        redirect: "error",
        signal: AbortSignal.timeout(10_000),
        headers: { accept: "application/json", access_token: token.trim() },
      });
    } catch {
      throw new HttpError(503, "asaas_balance_unavailable", "Saldo Asaas indisponível no momento.");
    }
    if (!providerResponse.ok) {
      throw new HttpError(424, "asaas_balance_unavailable", "Saldo Asaas indisponível no momento.");
    }

    const payload = (await providerResponse.json().catch(() => null)) as {
      balance?: unknown;
    } | null;
    const balanceCents = toCents(payload?.balance);
    if (balanceCents === null) {
      throw new HttpError(424, "asaas_balance_unavailable", "Saldo Asaas indisponível no momento.");
    }

    return jsonResponse(request, 200, {
      provider: "asaas",
      balanceCents,
      currency: "BRL",
      fetchedAt: new Date().toISOString(),
      externalEffects: false,
    });
  } catch (error) {
    return errorResponse(request, error);
  }
});
