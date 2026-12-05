/**
 * Padrões sugeridos de juros, multa e mora do tenant.
 *
 * Origem: `chargeTerms.suggestedDefaults` em config/tenants/<slug>/business-rules.json.
 * A geração do tenant (tools/provision, `pnpm client:<cliente>:validate`) copia
 * esses valores para `metadata.chargeTermsDefaults`, que chega ao web pelo
 * tenant.generated.json ou pela Edge Function tenant-runtime. São só sugestões
 * para pré-preencher o formulário: o operador pode mudar em cada cobrança.
 */

export type ChargeTermsKind = "vehicleSale" | "vehicleRental" | "propertyLease" | "manualCharge";

export interface SuggestedChargeTerms {
  financingMonthlyRateBasisPoints: number;
  lateFeeBasisPoints: number;
  lateInterestMonthlyBasisPoints: number;
  graceDays: number;
  earlyPaymentDiscountBasisPoints: number;
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function nonNegativeInteger(value: unknown, max: number): number | undefined {
  return typeof value === "number" && Number.isSafeInteger(value) && value >= 0 && value <= max
    ? value
    : undefined;
}

/**
 * Lê a sugestão do tenant para o tipo de cobrança. Campo ausente ou inválido
 * volta `undefined` e a tela usa o padrão genérico daquele campo.
 */
export function suggestedChargeTerms(
  tenant: { metadata?: Record<string, unknown> },
  kind: ChargeTermsKind,
): Partial<SuggestedChargeTerms> | undefined {
  const root = tenant.metadata?.chargeTermsDefaults;
  if (!isRecord(root) || !isRecord(root.defaults)) return undefined;
  const raw = root.defaults[kind];
  if (!isRecord(raw)) return undefined;

  const parsed: Partial<SuggestedChargeTerms> = {};
  const financing = nonNegativeInteger(raw.financingMonthlyRateBasisPoints, 2_000);
  const lateFee = nonNegativeInteger(raw.lateFeeBasisPoints, 10_000);
  const lateInterest = nonNegativeInteger(raw.lateInterestMonthlyBasisPoints, 2_000);
  const grace = nonNegativeInteger(raw.graceDays, 90);
  const discount = nonNegativeInteger(raw.earlyPaymentDiscountBasisPoints, 10_000);
  if (financing !== undefined) parsed.financingMonthlyRateBasisPoints = financing;
  if (lateFee !== undefined) parsed.lateFeeBasisPoints = lateFee;
  if (lateInterest !== undefined) parsed.lateInterestMonthlyBasisPoints = lateInterest;
  if (grace !== undefined) parsed.graceDays = grace;
  if (discount !== undefined) parsed.earlyPaymentDiscountBasisPoints = discount;
  return Object.keys(parsed).length > 0 ? parsed : undefined;
}
