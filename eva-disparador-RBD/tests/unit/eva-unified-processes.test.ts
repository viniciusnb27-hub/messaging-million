import { describe, expect, it } from "vitest";
import {
  AUTHORITIES,
  INVARIANTS,
  PROCESS_CONTRACTS,
  PROCESS_IDS,
  authorize,
} from "../../src/lib/eva/unified/processes";

describe("EVA unified core process contracts", () => {
  it("declares the three ordered, pure flows", () => {
    expect(Object.keys(PROCESS_CONTRACTS)).toEqual(Object.values(PROCESS_IDS));
    expect(PROCESS_CONTRACTS[PROCESS_IDS.customerLifecycle].transitions).toEqual([
      ["lead", "sale"],
      ["sale", "active_customer"],
      ["active_customer", "closed"],
    ]);
    expect(PROCESS_CONTRACTS[PROCESS_IDS.sellerCompensation].transitions).toEqual([
      ["seller", "target"],
      ["target", "commission"],
      ["commission", "payment"],
      ["payment", "closed"],
    ]);
    expect(PROCESS_CONTRACTS[PROCESS_IDS.accountReconciliation].transitions).toEqual([
      ["account", "approval"],
      ["approval", "payment"],
      ["payment", "reconciliation"],
      ["reconciliation", "closed"],
    ]);
  });

  it("keeps money commands out of People and Seller authority", () => {
    for (const authority of ["people", "seller"] as const) {
      expect(AUTHORITIES[authority]).not.toContain("authorize_payment");
      expect(AUTHORITIES[authority]).not.toContain("approve_commission");
    }
    expect(INVARIANTS).toEqual(
      expect.arrayContaining([
        "seller_cannot_approve_own_commission",
        "payment_requires_approval",
        "reconciliation_is_after_payment",
      ]),
    );
  });

  it("fails closed for a supervisor outside the explicit allowlist", () => {
    expect(
      authorize("approve_account", {
        authority: "supervisor",
        actorId: "sup-9",
        supervisorAllowlist: ["sup-1"],
      }),
    ).toEqual({ allowed: false, reason: "supervisor_not_allowlisted" });
    expect(
      authorize("approve_account", {
        authority: "supervisor",
        actorId: "sup-1",
        supervisorAllowlist: ["sup-1"],
      }).allowed,
    ).toBe(true);
  });

  it("enforces separation, approval, payment, and closed-state invariants", () => {
    expect(
      authorize("approve_commission", {
        authority: "supervisor",
        actorId: "seller-1",
        sellerId: "seller-1",
        supervisorAllowlist: ["seller-1"],
      }).reason,
    ).toBe("seller_cannot_approve_own_commission");
    expect(authorize("request_payment", { authority: "c_level", actorId: "c1" }).reason).toBe(
      "payment_requires_approval",
    );
    expect(
      authorize("reconcile_payment", { authority: "c_level", actorId: "c1", paid: false }).reason,
    ).toBe("reconciliation_requires_payment");
    expect(
      authorize("qualify_lead", { authority: "c_level", actorId: "c1", processState: "closed" })
        .reason,
    ).toBe("closed_process_is_immutable");
  });
});
