export const CARDAPIO_DIGITAL_CODE = "CARDAPIO_DIGITAL" as const;
export const CARDAPIO_DIGITAL_SSO_ORIGIN = "https://cardapio.yattatecnologia.com";
export const CARDAPIO_DIGITAL_SSO_PATH = "/auth/sso";

export type ProductSsoHandoff = {
  targetUrl: string;
  expiresAt: string;
};

export type ProductSsoFunctionClient = {
  invoke: (
    name: string,
    options: { body: { empresaId: string } },
  ) => PromiseLike<{ data: unknown; error: { message?: string } | null }>;
};

/** UI affordance only: the Edge Function re-checks the same authority. */
export function canLaunchCardapioDigital(
  productStatus: string | null | undefined,
  empresaId: string | null | undefined,
  capabilities: readonly string[] | null | undefined,
) {
  return Boolean(
    productStatus === "active" &&
    empresaId &&
    (capabilities?.includes("*") || capabilities?.includes("product.mobipedidos.launch")),
  );
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

/**
 * The browser repeats the fixed-target validation before navigation. The Edge
 * Function and private broker remain authoritative for authentication,
 * capability, entitlement, one-time token and expiry checks.
 */
export function isCardapioDigitalSsoTarget(value: unknown): value is string {
  if (typeof value !== "string") return false;

  try {
    const target = new URL(value);
    const token = target.searchParams.get("handoff");
    return (
      target.origin === CARDAPIO_DIGITAL_SSO_ORIGIN &&
      target.protocol === "https:" &&
      target.hostname === "cardapio.yattatecnologia.com" &&
      !target.username &&
      !target.password &&
      !target.port &&
      target.pathname === CARDAPIO_DIGITAL_SSO_PATH &&
      !target.hash &&
      target.searchParams.size === 1 &&
      /^[A-Za-z0-9_-]{43,256}$/.test(token ?? "")
    );
  } catch {
    return false;
  }
}

export async function requestCardapioDigitalSsoHandoff(
  client: ProductSsoFunctionClient,
  empresaId: string,
): Promise<ProductSsoHandoff> {
  if (!empresaId) throw new Error("Selecione uma operação antes de abrir o Cardápio Digital.");

  const { data, error } = await client.invoke("product-sso-handoff", {
    body: { empresaId },
  });
  if (error) throw new Error(error.message || "product_sso_unavailable");
  if (
    !isRecord(data) ||
    !isCardapioDigitalSsoTarget(data.targetUrl) ||
    typeof data.expiresAt !== "string"
  ) {
    throw new Error("product_sso_unavailable");
  }

  return { targetUrl: data.targetUrl, expiresAt: data.expiresAt };
}
