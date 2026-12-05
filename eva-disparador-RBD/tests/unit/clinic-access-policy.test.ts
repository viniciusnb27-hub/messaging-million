import { describe, expect, it } from "vitest";
import {
  decideClinicAccess,
  type ClinicAccessPolicyInput,
} from "../../supabase/functions/_shared/clinic-access-policy.ts";

const scope = {
  empresaId: "empresa",
  productId: "MOBIMEDICAL",
  beneficiaryClientId: "beneficiary",
};
const base = (): ClinicAccessPolicyInput => ({
  scope,
  ownActiveSession: null,
  trialState: "CONSUMED",
  payment: { scope, status: "NONE" },
  paidEntitlement: null,
});

describe("clinic access policy", () => {
  it("reuses only a runtime-active session for its exact canonical scope", () => {
    expect(
      decideClinicAccess({ ...base(), ownActiveSession: { scope, status: "ACTIVE" } }),
    ).toEqual({ decision: "REUSE_ACTIVE_SESSION", reason: "OWN_ACTIVE_SESSION" });
    expect(
      decideClinicAccess({ ...base(), ownActiveSession: { scope, status: "CLOSED" } }),
    ).toEqual({ decision: "DENY", reason: "SESSION_NOT_ACTIVE" });
    expect(
      decideClinicAccess({
        ...base(),
        ownActiveSession: { scope: { ...scope, beneficiaryClientId: "other" }, status: "ACTIVE" },
      }),
    ).toEqual({ decision: "DENY", reason: "SESSION_SCOPE_MISMATCH" });
  });
  it("requires claim for the one unused trial and keeps reserved/unknown states closed", () => {
    expect(decideClinicAccess({ ...base(), trialState: "UNUSED" })).toEqual({
      decision: "REQUIRE_ATOMIC_TRIAL_CLAIM",
      reason: "TRIAL_UNUSED",
      atomicClaimRequired: true,
    });
    expect(decideClinicAccess({ ...base(), trialState: "RESERVED" })).toEqual({
      decision: "PENDING",
      reason: "TRIAL_RESERVATION_PENDING",
    });
    expect(decideClinicAccess({ ...base(), trialState: "unknown" })).toEqual({
      decision: "DENY",
      reason: "TRIAL_STATE_UNKNOWN",
    });
  });
  it("prioritizes a scoped paid benefit over an unused trial", () => {
    const entitled = { scope, status: "ACTIVE", validNow: true, remainingUses: 1 };
    for (const beneficiaryClientId of ["beneficiary", "dependent"]) {
      const beneficiaryScope = { ...scope, beneficiaryClientId };
      expect(
        decideClinicAccess({
          ...base(),
          scope: beneficiaryScope,
          trialState: "UNUSED",
          payment: { scope: beneficiaryScope, status: "RECEIVED" },
          paidEntitlement: { ...entitled, scope: beneficiaryScope },
        }),
      ).toEqual({
        decision: "ALLOW_PAID_ACCESS",
        reason: "PAYMENT_RECEIVED_AND_ENTITLED",
        atomicQuotaClaimRequired: true,
      });
    }
  });
  it("does not open a paid session while trial reservation or unknown state is pending", () => {
    const paid = {
      payment: { scope, status: "RECEIVED" as const },
      paidEntitlement: { scope, status: "ACTIVE", validNow: true, remainingUses: 1 },
    };
    expect(decideClinicAccess({ ...base(), trialState: "RESERVED", ...paid })).toEqual({
      decision: "PENDING",
      reason: "TRIAL_RESERVATION_PENDING",
    });
    expect(decideClinicAccess({ ...base(), trialState: "UNKNOWN", ...paid })).toEqual({
      decision: "DENY",
      reason: "TRIAL_STATE_UNKNOWN",
    });
  });
  it("does not fall back to the free trial for foreign or reversed paid evidence", () => {
    const entitled = { scope, status: "ACTIVE", validNow: true, remainingUses: 1 };
    expect(
      decideClinicAccess({
        ...base(),
        trialState: "UNUSED",
        payment: { scope: { ...scope, beneficiaryClientId: "other" }, status: "RECEIVED" },
        paidEntitlement: entitled,
      }),
    ).toEqual({ decision: "DENY", reason: "PAYMENT_SCOPE_MISMATCH" });
    expect(
      decideClinicAccess({
        ...base(),
        trialState: "UNUSED",
        payment: { scope, status: "REFUNDED" },
        paidEntitlement: entitled,
      }),
    ).toEqual({ decision: "DENY", reason: "PAYMENT_REVERSED" });
  });
  it("keeps pending or merely confirmed payment from becoming paid access", () => {
    const entitled = { scope, status: "ACTIVE", validNow: true, remainingUses: 1 };
    for (const status of ["PENDING", "CONFIRMED"] as const)
      expect(
        decideClinicAccess({
          ...base(),
          trialState: "UNUSED",
          payment: { scope, status },
          paidEntitlement: entitled,
        }),
      ).toEqual({ decision: "DENY", reason: "PAYMENT_NOT_RECEIVED" });
    expect(
      decideClinicAccess({ ...base(), trialState: "UNUSED", payment: null, paidEntitlement: null }),
    ).toEqual({
      decision: "REQUIRE_ATOMIC_TRIAL_CLAIM",
      reason: "TRIAL_UNUSED",
      atomicClaimRequired: true,
    });
  });
  it("requires scoped RECEIVED payment, active entitlement, and a quota claim", () => {
    const entitled = { scope, status: "ACTIVE", validNow: true, remainingUses: null };
    expect(
      decideClinicAccess({
        ...base(),
        payment: { scope, status: "RECEIVED" },
        paidEntitlement: entitled,
      }),
    ).toEqual({
      decision: "ALLOW_PAID_ACCESS",
      reason: "PAYMENT_RECEIVED_AND_ENTITLED",
      atomicQuotaClaimRequired: true,
    });
    expect(
      decideClinicAccess({
        ...base(),
        payment: { scope, status: "CONFIRMED" },
        paidEntitlement: entitled,
      }),
    ).toEqual({ decision: "DENY", reason: "PAYMENT_NOT_RECEIVED" });
    expect(
      decideClinicAccess({
        ...base(),
        payment: { scope, status: "RECEIVED" },
        paidEntitlement: { ...entitled, validNow: false },
      }),
    ).toEqual({ decision: "DENY", reason: "PAID_ENTITLEMENT_INACTIVE" });
  });
  it("does not reset a consumed trial after refund or chargeback", () => {
    const entitled = { scope, status: "ACTIVE", validNow: true, remainingUses: 1 };
    for (const status of ["REFUNDED", "CHARGEBACK"] as const)
      expect(
        decideClinicAccess({ ...base(), payment: { scope, status }, paidEntitlement: entitled }),
      ).toEqual({ decision: "DENY", reason: "PAYMENT_REVERSED" });
  });
  it("fails closed for malformed, foreign, or depleted evidence", () => {
    const entitled = { scope, status: "ACTIVE", validNow: true, remainingUses: null };
    expect(decideClinicAccess({ ...base(), scope: { ...scope, beneficiaryClientId: "" } })).toEqual(
      { decision: "DENY", reason: "INVALID_SCOPE" },
    );
    expect(
      decideClinicAccess({
        ...base(),
        payment: { scope: { ...scope, productId: "OTHER" }, status: "RECEIVED" },
        paidEntitlement: entitled,
      }),
    ).toEqual({ decision: "DENY", reason: "PAYMENT_SCOPE_MISMATCH" });
    expect(
      decideClinicAccess({
        ...base(),
        payment: { scope, status: "RECEIVED" },
        paidEntitlement: { ...entitled, scope: { ...scope, empresaId: "other" } },
      }),
    ).toEqual({ decision: "DENY", reason: "PAID_ENTITLEMENT_SCOPE_MISMATCH" });
    expect(
      decideClinicAccess({
        ...base(),
        payment: { scope, status: "RECEIVED" },
        paidEntitlement: { ...entitled, remainingUses: 0 },
      }),
    ).toEqual({ decision: "DENY", reason: "PAID_ENTITLEMENT_QUOTA_UNAVAILABLE" });
  });
});
