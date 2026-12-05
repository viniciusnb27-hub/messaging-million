export const CARDAPIO_PRODUCT_CODE = "CARDAPIO_DIGITAL" as const;
export const CARDAPIO_SSO_TARGET = "https://cardapio.yattatecnologia.com/auth/sso" as const;
const HANDOFF_TTL_SECONDS = "60";

export type ProductSsoBroker = {
  rpc: (
    name: string,
    args: Record<string, string>,
  ) => PromiseLike<{ data: unknown; error: unknown | null }>;
};

export class ProductSsoHandoffError extends Error {
  constructor(
    public readonly status: number,
    public readonly code: string,
    message: string,
  ) {
    super(message);
  }
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function buildTargetUrl(token: unknown): string {
  if (typeof token !== "string" || !/^[A-Za-z0-9_-]{43,256}$/.test(token)) {
    throw new ProductSsoHandoffError(503, "product_sso_unavailable", "Produto indisponível.");
  }

  const target = new URL(CARDAPIO_SSO_TARGET);
  // The target is a compile-time allowlist, never browser input.
  if (
    target.protocol !== "https:" ||
    target.hostname !== "cardapio.yattatecnologia.com" ||
    target.username ||
    target.password ||
    target.port ||
    target.pathname !== "/auth/sso" ||
    target.hash
  ) {
    throw new ProductSsoHandoffError(503, "product_sso_unavailable", "Produto indisponível.");
  }
  target.searchParams.set("handoff", token);
  return target.toString();
}

export function isProductSsoHandoffEnabled(
  mode: string | undefined,
  cardapioEnabled: string | undefined,
): boolean {
  return mode === "staging" && cardapioEnabled === "true";
}

/**
 * Uses the private broker RPC introduced by
 * 20260830160000_eva_cardapio_digital_private_broker.sql.  The RPC repeats
 * membership, product access, entitlement, and provisioning checks with the
 * authenticated user id before it issues a single-use token.
 */
export async function issueProductSsoHandoff(
  broker: ProductSsoBroker,
  input: { empresaId: string; userId: string },
): Promise<{ targetUrl: string; expiresAt: string }> {
  // Public service-role wrapper of private.eva_cardapio_broker_issue_handoff.
  const { data, error } = await broker.rpc("eva_product_control_handoff_issue", {
    p_product_code: CARDAPIO_PRODUCT_CODE,
    p_tenant_id: input.empresaId,
    p_subject_id: input.userId,
    p_redirect_uri: CARDAPIO_SSO_TARGET,
    p_ttl_seconds: HANDOFF_TTL_SECONDS,
  });

  if (error || !isRecord(data) || typeof data.expiresAt !== "string") {
    throw new ProductSsoHandoffError(503, "product_sso_unavailable", "Produto indisponível.");
  }

  return { targetUrl: buildTargetUrl(data.token), expiresAt: data.expiresAt };
}
