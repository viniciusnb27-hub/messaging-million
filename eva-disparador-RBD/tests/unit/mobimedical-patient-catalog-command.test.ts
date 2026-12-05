import { describe, expect, it } from "vitest";
import {
  buildMobimedicalPatientCatalogCommand,
  MOBIMEDICAL_PRODUCT_ID,
  type PatientCatalogApprovalInput,
  type PatientCatalogOffer,
} from "../../supabase/functions/_shared/mobimedical-patient-catalog-command";

const empresaId = "10000000-0000-4000-8000-000000000001";
const offerId = "20000000-0000-4000-8000-000000000002";
const actorId = "30000000-0000-4000-8000-000000000003";
const commandId = "40000000-0000-4000-8000-000000000004";
const now = Date.parse("2026-10-07T12:00:00.000Z");

function input(overrides: Partial<PatientCatalogApprovalInput> = {}): PatientCatalogApprovalInput {
  return {
    action: "approve_patient_catalog",
    empresa_id: empresaId,
    offer_id: offerId,
    plan_code: "DUAL",
    idempotency_key: "patient-catalog-approval-attempt-1",
    reason: "Aprovação do plano mensal Dual.",
    ...overrides,
  };
}

function offer(overrides: Partial<PatientCatalogOffer> = {}): PatientCatalogOffer {
  return {
    id: offerId,
    empresa_id: empresaId,
    amount_cents: 5990,
    billing_interval: "monthly",
    active: true,
    legacy_id: null,
    legacy_source: "eva_mobimedical_plan_control",
    sale_product_id: MOBIMEDICAL_PRODUCT_ID,
    sale_approval: {
      actorId: "60000000-0000-4000-8000-000000000006",
      approvedAt: new Date(now - 60_000).toISOString(),
      commandId,
      legalIdentityHash: "a".repeat(64),
      offerHash: "b".repeat(64),
      offerId,
      productId: MOBIMEDICAL_PRODUCT_ID,
      reason: "Previously sealed commercial offer activation.",
      source: "mobimedical_plan_control",
      validFrom: new Date(now - 86_400_000).toISOString(),
      validUntil: "infinity",
      version: "commercial-offer-v3",
    },
    ...overrides,
  };
}

describe("MobiMedical patient catalog approval command", () => {
  it("maps only server-authenticated identity and sealed approval fields, replayably", () => {
    const first = buildMobimedicalPatientCatalogCommand(actorId, input(), offer(), now);
    const replay = buildMobimedicalPatientCatalogCommand(actorId, input(), offer(), now);
    expect(first).toEqual(replay);
    expect(first).toEqual({
      name: "eva_finance_approve_patient_plan_offer",
      args: {
        p_empresa_id: empresaId,
        p_actor_user_id: actorId,
        p_offer_id: offerId,
        p_product_id: MOBIMEDICAL_PRODUCT_ID,
        p_plan_code: "DUAL",
        p_source: "mobimedical_plan_control",
        p_version: "commercial-offer-v3",
        p_valid_from: new Date(now - 86_400_000).toISOString(),
        p_valid_until: "infinity",
        p_idempotency_key: "patient-catalog-approval-attempt-1",
        p_reason: "Aprovação do plano mensal Dual.",
      },
    });
  });

  it("binds the four Empresa offers only at R$ 39,90 per life", () => {
    for (const [lives, amount] of [
      [1, 3990],
      [2, 7980],
      [3, 11970],
      [4, 15960],
    ] as const) {
      const planCode = `COMPANY_${lives}` as PatientCatalogApprovalInput["plan_code"];
      expect(
        buildMobimedicalPatientCatalogCommand(
          actorId,
          input({ plan_code: planCode }),
          offer({ amount_cents: amount }),
          now,
        ).args.p_plan_code,
      ).toBe(planCode);
      expect(() =>
        buildMobimedicalPatientCatalogCommand(
          actorId,
          input({ plan_code: planCode }),
          offer({ amount_cents: amount + 1 }),
          now,
        ),
      ).toThrow("patient_catalog_approval_denied");
    }
  });

  it("also binds Empresa 2 a 4 vidas at the new price (the database checks the flag)", () => {
    for (const [lives, amount] of [
      [2, 5990],
      [3, 8990],
      [4, 10890],
    ] as const) {
      const planCode = `COMPANY_${lives}` as PatientCatalogApprovalInput["plan_code"];
      expect(
        buildMobimedicalPatientCatalogCommand(
          actorId,
          input({ plan_code: planCode }),
          offer({ amount_cents: amount, legacy_id: `pa_empresa_${lives}` }),
          now,
        ).args.p_plan_code,
      ).toBe(planCode);
    }
    expect(() =>
      buildMobimedicalPatientCatalogCommand(
        actorId,
        input({ plan_code: "COMPANY_1" }),
        offer({ amount_cents: 5990 }),
        now,
      ),
    ).toThrow("patient_catalog_approval_denied");
  });

  it("rejects forged actor authority in the strict action payload", () => {
    expect(() =>
      buildMobimedicalPatientCatalogCommand(
        actorId,
        { ...input(), actor_user_id: "50000000-0000-4000-8000-000000000005" },
        offer(),
        now,
      ),
    ).toThrow("patient_catalog_approval_denied");
  });

  it.each([
    ["inactive", offer({ active: false }), input()],
    ["unapproved", offer({ sale_approval: null }), input()],
    [
      "wrong product",
      offer({
        sale_product_id: "50000000-0000-4000-8000-000000000005",
        sale_approval: {
          ...(offer().sale_approval as object),
          productId: "50000000-0000-4000-8000-000000000005",
        },
      }),
      input(),
    ],
    ["wrong price", offer({ amount_cents: 5900 }), input()],
    ["wrong plan code", offer({ amount_cents: 3990, legacy_id: "pa_individual" }), input()],
    [
      "expired sealed approval",
      offer({
        sale_approval: {
          ...(offer().sale_approval as object),
          validUntil: new Date(now - 1).toISOString(),
        },
      }),
      input(),
    ],
  ])(
    "denies %s without creating patient catalog authority",
    (_case, invalidOffer, invalidInput) => {
      expect(() =>
        buildMobimedicalPatientCatalogCommand(actorId, invalidInput, invalidOffer, now),
      ).toThrow("patient_catalog_approval_denied");
    },
  );
});
