// Conta Asaas PADRÃO: é da MOBIMEDICAL (CNPJ 67.043.320/0001-08), não da EVA/Yatta (dono,
// 29/10/2026). A EVA/Yatta e as empresas clientes (Cruzeiro, Celomar...) cobram pela própria
// conta de cobrança (private.eva_billing_accounts); nenhuma delas cobra pela conta padrão.
//
// The production Asaas key lives in the Edge secret "production" (owner,
// 23/10/2026); the Vault key stays as the fallback. The value is never logged
// or returned to a caller.
export function edgeAsaasProductionToken(): string | null {
  const runtime = (
    globalThis as { Deno?: { env?: { get?: (name: string) => string | undefined } } }
  ).Deno;
  const value = runtime?.env?.get?.("production")?.trim();
  return value?.startsWith("$aact_prod_") ? value : null;
}

type RpcClient = {
  rpc: (
    fn: string,
    args?: Record<string, unknown>,
  ) => PromiseLike<{ data: unknown; error: unknown }>;
};

export async function asaasRuntimeToken(
  service: RpcClient,
): Promise<{ data: unknown; error: unknown }> {
  const edge = edgeAsaasProductionToken();
  if (edge) return { data: edge, error: null };
  return await service.rpc("eva_finance_asaas_runtime_secret");
}

export const BILLING_ACCOUNT_REQUIRED_CODE = "billing_account_required";
export const BILLING_ACCOUNT_REQUIRED_MESSAGE =
  "Cadastre a conta de cobrança da empresa antes de cobrar (a conta padrão é da MobiMedical).";

/**
 * Chave da conta padrão só para a empresa dona dela (MobiMedical). Qualquer outra empresa recebe
 * `refused: true` antes de a chave ser lida: o checkout recusa, e o dinheiro de uma empresa nunca
 * cai na carteira de outra. Falha ao conferir = recusa (fail-closed).
 */
export async function asaasDefaultAccountToken(
  service: RpcClient,
  empresaId: string,
): Promise<{ data: unknown; error: unknown; refused: boolean }> {
  const { data, error } = await service.rpc("eva_billing_default_account_allowed", {
    p_empresa_id: empresaId,
  });
  const allowed =
    !error &&
    typeof data === "object" &&
    data !== null &&
    (data as Record<string, unknown>).allowed === true;
  if (!allowed) {
    return { data: null, error: error ?? { code: BILLING_ACCOUNT_REQUIRED_CODE }, refused: !error };
  }
  return { ...(await asaasRuntimeToken(service)), refused: false };
}
