export const MOBIMEDICAL_PRODUCT_ID = "60b8234a-cc43-4976-81ed-2919b3fde541";

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const HASH = /^[0-9a-f]{64}$/;
// Empresa 2 a 4 vidas: o preço de hoje (39,90 por vida) ou o da flag eva.proposta_empresa_preco_faixa
// (20261031260000). O banco decide pela flag qual vale; aqui só se recusa valor fora dos dois.
const PLAN_TERMS = {
  INDIVIDUAL: { amountsCents: [3990], legacyId: "pa_individual" },
  DUAL: { amountsCents: [5990], legacyId: "pa_duplo" },
  FAMILY: { amountsCents: [8990], legacyId: "pa_familiar" },
  COMPANY_1: { amountsCents: [3990], legacyId: "pa_empresa_1" },
  COMPANY_2: { amountsCents: [7980, 5990], legacyId: "pa_empresa_2" },
  COMPANY_3: { amountsCents: [11970, 8990], legacyId: "pa_empresa_3" },
  COMPANY_4: { amountsCents: [15960, 10890], legacyId: "pa_empresa_4" },
} as const satisfies Record<string, { amountsCents: readonly number[]; legacyId: string }>;

export type PatientCatalogApprovalInput = {
  action: "approve_patient_catalog";
  empresa_id: string;
  offer_id: string;
  plan_code: keyof typeof PLAN_TERMS;
  idempotency_key: string;
  reason: string;
};

export type PatientCatalogOffer = {
  id: string;
  empresa_id: string;
  amount_cents: number;
  billing_interval: string;
  active: boolean;
  legacy_id: string | null;
  legacy_source: string | null;
  sale_product_id: string | null;
  sale_approval: unknown;
};

function fail(): never {
  throw new Error("patient_catalog_approval_denied");
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return !!value && typeof value === "object" && !Array.isArray(value);
}

function timestamp(value: unknown, allowInfinity = false): number {
  if (allowInfinity && value === "infinity") return Number.POSITIVE_INFINITY;
  if (typeof value !== "string" || !value || value.length > 64) return fail();
  const result = Date.parse(value);
  if (!Number.isFinite(result)) return fail();
  return result;
}

function assertStrictInput(input: unknown): asserts input is PatientCatalogApprovalInput {
  if (!isRecord(input)) return fail();
  const keys = Object.keys(input).sort();
  const expected = [
    "action",
    "empresa_id",
    "idempotency_key",
    "offer_id",
    "plan_code",
    "reason",
  ].sort();
  if (
    keys.length !== expected.length ||
    keys.some((key, index) => key !== expected[index]) ||
    input.action !== "approve_patient_catalog" ||
    typeof input.empresa_id !== "string" ||
    !UUID.test(input.empresa_id) ||
    typeof input.offer_id !== "string" ||
    !UUID.test(input.offer_id) ||
    typeof input.plan_code !== "string" ||
    !Object.hasOwn(PLAN_TERMS, input.plan_code) ||
    typeof input.idempotency_key !== "string" ||
    !input.idempotency_key.trim() ||
    input.idempotency_key.length > 255 ||
    typeof input.reason !== "string" ||
    !input.reason.trim() ||
    input.reason.length > 1000
  )
    return fail();
}

function sealedApproval(value: unknown, offer: PatientCatalogOffer, now: number) {
  if (!isRecord(value)) return fail();
  const approval = value;
  if (
    approval.offerId !== offer.id ||
    approval.productId !== MOBIMEDICAL_PRODUCT_ID ||
    typeof approval.source !== "string" ||
    !approval.source.trim() ||
    approval.source.length > 512 ||
    typeof approval.version !== "string" ||
    !approval.version.trim() ||
    approval.version.length > 120 ||
    !UUID.test(String(approval.commandId)) ||
    !UUID.test(String(approval.actorId)) ||
    !HASH.test(String(approval.offerHash)) ||
    !HASH.test(String(approval.legalIdentityHash))
  )
    return fail();
  const validFrom = timestamp(approval.validFrom);
  const validUntil = timestamp(approval.validUntil, true);
  const approvedAt = timestamp(approval.approvedAt);
  if (validFrom > now || validUntil <= now || validFrom >= validUntil || approvedAt > now)
    return fail();
  return {
    approval,
    validFrom: String(approval.validFrom),
    validUntil: String(approval.validUntil),
  };
}

function assertOffer(input: PatientCatalogApprovalInput, offer: PatientCatalogOffer, now: number) {
  const terms = PLAN_TERMS[input.plan_code];
  if (
    !offer ||
    offer.id !== input.offer_id ||
    offer.empresa_id !== input.empresa_id ||
    offer.active !== true ||
    !(terms.amountsCents as readonly number[]).includes(offer.amount_cents) ||
    offer.billing_interval !== "monthly" ||
    offer.sale_product_id !== MOBIMEDICAL_PRODUCT_ID ||
    (offer.legacy_id !== terms.legacyId && offer.legacy_source !== "eva_mobimedical_plan_control")
  )
    return fail();
  return sealedApproval(offer.sale_approval, offer, now);
}

/** Build a service-only catalog receipt request from an already sealed sale approval. */
export function buildMobimedicalPatientCatalogCommand(
  authenticatedActorId: string,
  input: unknown,
  offer: PatientCatalogOffer,
  now = Date.now(),
) {
  assertStrictInput(input);
  if (!UUID.test(authenticatedActorId)) return fail();
  const { approval, validFrom, validUntil } = assertOffer(input, offer, now);
  return {
    name: "eva_finance_approve_patient_plan_offer",
    args: {
      p_empresa_id: input.empresa_id,
      p_actor_user_id: authenticatedActorId,
      p_offer_id: offer.id,
      p_product_id: MOBIMEDICAL_PRODUCT_ID,
      p_plan_code: input.plan_code,
      p_source: approval.source as string,
      p_version: approval.version as string,
      p_valid_from: validFrom,
      p_valid_until: validUntil,
      p_idempotency_key: input.idempotency_key,
      p_reason: input.reason.trim(),
    },
  };
}
