export type SaleCheckoutAction =
  | {
      action: "issue";
      empresa_id: string;
      contract_id: string;
      installment_id: string;
      idempotency_key: string;
      acknowledge_external_effect: true;
      reason: string;
    }
  | { action: "reconcile"; empresa_id: string; intent_id: string; reason: string };

const UUID = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i;
const PRODUCT_CODE = /^[A-Z0-9_:-]{1,64}$/;
const MAX_AUTHORIZATIONS_BYTES = 16_384;
const MAX_AUTHORIZATIONS = 32;

type CheckoutAuthorization = {
  empresaId: string;
  productCode: string;
  enabled: boolean;
};

/**
 * Checkout is deliberately isolated from EXTERNAL_EFFECTS/EVA_EXTERNAL_EFFECTS:
 * those global switches keep the private LLM boundary fail-closed. A sale can
 * proceed only with both the narrow checkout switch and an exact, server-only
 * empresa/product authorization. Invalid or ambiguous configuration denies.
 */
export function isCheckoutEffectsEnabled(
  env: Record<string, string | undefined>,
  empresaId: string,
  productCode: string,
): boolean {
  if (
    env.EVA_ASAAS_CHECKOUT_ENABLED !== "true" ||
    !UUID.test(empresaId) ||
    !PRODUCT_CODE.test(productCode)
  )
    return false;

  const raw = env.EVA_ASAAS_CHECKOUT_AUTHORIZATIONS;
  if (!raw || new TextEncoder().encode(raw).byteLength > MAX_AUTHORIZATIONS_BYTES) return false;

  let entries: unknown;
  try {
    entries = JSON.parse(raw);
  } catch {
    return false;
  }
  if (!Array.isArray(entries) || entries.length === 0 || entries.length > MAX_AUTHORIZATIONS)
    return false;

  const parsed: CheckoutAuthorization[] = [];
  for (const entry of entries) {
    if (!entry || typeof entry !== "object" || Array.isArray(entry)) return false;
    const value = entry as Record<string, unknown>;
    if (
      Object.keys(value).length !== 3 ||
      !UUID.test(String(value.empresaId ?? "")) ||
      !PRODUCT_CODE.test(String(value.productCode ?? "")) ||
      typeof value.enabled !== "boolean"
    )
      return false;
    parsed.push({
      empresaId: String(value.empresaId),
      productCode: String(value.productCode),
      enabled: value.enabled,
    });
  }

  const matches = parsed.filter(
    (entry) => entry.empresaId === empresaId && entry.productCode === productCode,
  );
  return matches.length === 1 && matches[0].enabled;
}
