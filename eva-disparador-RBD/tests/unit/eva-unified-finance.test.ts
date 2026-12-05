import { describe, expect, it } from "vitest";
import {
  COMMISSION_STATES,
  authorizePayout,
  createCommission,
  reconcileCommission,
  transitionCommission,
  validatePolicy,
} from "../../src/lib/eva/unified/finance";

const policy = { id: "commission", version: "11.0.0", effectiveFrom: "2026-01-01T00:00:00.000Z" };
const draft = () =>
  createCommission({
    id: "com-1",
    sellerId: "seller-1",
    amountCents: 12500,
    occurredAt: "2026-08-21T12:00:00.000Z",
    policy,
  });

describe("EVA unified Finance V11 pure contract", () => {
  it("declares the complete commission state vocabulary", () => {
    expect(COMMISSION_STATES).toEqual([
      "ESTIMATED",
      "PROVISIONED",
      "APPROVED",
      "SCHEDULED",
      "PAID",
      "HELD",
      "ADJUSTED",
    ]);
  });

  it("requires a valid policy version and effective window", () => {
    expect(validatePolicy({ ...policy, version: "" }).ok).toBe(false);
    expect(
      createCommission({
        id: "com-1",
        sellerId: "seller-1",
        amountCents: 12500,
        occurredAt: "2025-12-31T23:59:59.000Z",
        policy,
      }).ok,
    ).toBe(false);
  });

  it("permits only explicit monotonic commission transitions", () => {
    const record = draft();
    expect(record.ok).toBe(true);
    if (!record.ok) return;
    expect(transitionCommission(record.value, "PROVISIONED").ok).toBe(true);
    expect(transitionCommission(record.value, "PAID").reason).toBe("invalid_transition");
  });

  it("fails closed until scheduled commission is fully reconciled", () => {
    const record = draft();
    expect(record.ok).toBe(true);
    if (!record.ok) return;
    const scheduled = { ...record.value, state: "SCHEDULED" as const };
    expect(authorizePayout(scheduled)).toEqual({ ok: false, reason: "reconciliation_required" });
    const reconciled = reconcileCommission(scheduled, {
      commissionId: "com-1",
      reference: "bank-1",
      reconciledAt: "2026-08-22T12:00:00.000Z",
      matchesAmount: true,
      matchesReference: true,
    });
    expect(reconciled.ok).toBe(true);
    if (reconciled.ok) {
      const payout = authorizePayout(reconciled.value);
      expect(payout.ok).toBe(true);
      if (payout.ok) expect(payout.value.state).toBe("PAID");
    }
  });
});
