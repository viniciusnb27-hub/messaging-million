import { describe, expect, it, vi } from "vitest";
import {
  runSaasReconciliation,
  saasReconcileDecision,
  type SaasReconcileCandidate,
  type SaasReconciliationDependencies,
} from "../../supabase/functions/_shared/asaas-saas-reconciliation.ts";
import type { AsaasPayment } from "../../supabase/functions/_shared/gestor/asaas-client.ts";

const INVOICE = "33333333-3333-4333-8333-333333333333";
const candidate: SaasReconcileCandidate = {
  invoiceId: INVOICE,
  paymentId: "pay_1",
  billingAccountId: "22222222-2222-4222-8222-222222222222",
  accountRef: "acc-yatta",
  environment: "production",
};
const payment = (extra: Partial<AsaasPayment> = {}): AsaasPayment => ({
  id: "pay_1",
  customer: "cus_1",
  status: "RECEIVED",
  billingType: "BOLETO",
  valueCents: 12345n,
  netValueCents: 12000n,
  dueDate: "2026-11-10",
  description: null,
  externalReference: `gf-saas:${INVOICE}`,
  invoiceUrl: null,
  bankSlipUrl: null,
  paymentDate: "2026-11-05",
  deleted: false,
  ...extra,
});

function deps(
  readPayment: SaasReconciliationDependencies["readPayment"],
  data: unknown = { status: "APPLIED", outcome: "PAID" },
  candidates: SaasReconcileCandidate[] = [candidate],
) {
  const apply = vi.fn(async () => ({ data, error: null as unknown }));
  const log = vi.fn();
  const dependencies: SaasReconciliationDependencies = {
    candidates: async () => candidates,
    readPayment,
    apply,
    log,
  };
  return { apply, log, dependencies };
}

describe("SaaS reconciliation decision", () => {
  it.each([
    ["RECEIVED", "PAYMENT_RECEIVED"],
    ["CONFIRMED", "PAYMENT_CONFIRMED"],
    ["RECEIVED_IN_CASH", "PAYMENT_RECEIVED"],
    ["DUNNING_RECEIVED", "PAYMENT_RECEIVED"],
  ])("settles %s with the webhook category", (status, eventType) => {
    expect(saasReconcileDecision(candidate, payment({ status }))).toEqual({
      kind: "apply",
      event: {
        eventId: "gf_saas_reconcile_pay_1",
        eventType,
        paymentId: "pay_1",
        paymentStatus: status,
        valueCents: 12345,
        paymentDate: "2026-11-05",
        externalReference: `gf-saas:${INVOICE}`,
        category: "PAYMENT",
      },
    });
  });

  it.each(["PENDING", "OVERDUE", "AWAITING_RISK_ANALYSIS"])("waits on %s", (status) => {
    expect(saasReconcileDecision(candidate, payment({ status }))).toEqual({ kind: "waiting" });
  });

  it("never settles a refunded, disputed, deleted or foreign payment", () => {
    for (const extra of [
      { status: "REFUNDED" },
      { status: "REFUND_REQUESTED" },
      { status: "CHARGEBACK_REQUESTED" },
      { deleted: true },
      { id: "pay_2" },
      { externalReference: "gf-saas:44444444-4444-4444-8444-444444444444" },
      { externalReference: null },
    ]) {
      expect(saasReconcileDecision(candidate, payment(extra)).kind).toBe("review");
    }
  });
});

describe("SaaS reconciliation run", () => {
  it("does nothing and reads nothing with an empty list", async () => {
    const readPayment = vi.fn();
    const { dependencies, apply } = deps(readPayment, undefined, []);
    await expect(runSaasReconciliation(dependencies)).resolves.toBeNull();
    expect(readPayment).not.toHaveBeenCalled();
    expect(apply).not.toHaveBeenCalled();
  });

  it("applies a paid invoice with the account of the invoice", async () => {
    const { dependencies, apply } = deps(async () => payment());
    await expect(runSaasReconciliation(dependencies)).resolves.toMatchObject({
      checked: 1,
      paid: 1,
      externalEffects: false,
    });
    expect(apply).toHaveBeenCalledWith(
      expect.objectContaining({
        target_account_ref: "acc-yatta",
        target_event: expect.objectContaining({ eventId: "gf_saas_reconcile_pay_1" }),
      }),
    );
  });

  it("counts a repeated event as unchanged and a wrong amount as review", async () => {
    const repeated = deps(async () => payment(), { status: "DUPLICATE" });
    await expect(runSaasReconciliation(repeated.dependencies)).resolves.toMatchObject({
      unchanged: 1,
      paid: 0,
    });
    const wrong = deps(async () => payment(), { status: "APPLIED", outcome: "AMOUNT_MISMATCH" });
    await expect(runSaasReconciliation(wrong.dependencies)).resolves.toMatchObject({
      review: 1,
      paid: 0,
    });
    expect(wrong.log).toHaveBeenCalledWith(expect.objectContaining({ reason: "AMOUNT_MISMATCH" }));
  });

  it("keeps going after one invoice fails", async () => {
    const other = { ...candidate, invoiceId: "55555555-5555-4555-8555-555555555555" };
    const read = vi
      .fn<SaasReconciliationDependencies["readPayment"]>()
      .mockRejectedValueOnce(new Error("asaas down"))
      .mockResolvedValueOnce(payment({ externalReference: `gf-saas:${other.invoiceId}` }));
    const { dependencies } = deps(read, undefined, [candidate, other]);
    await expect(runSaasReconciliation(dependencies)).resolves.toMatchObject({
      checked: 2,
      failed: 1,
      paid: 1,
    });
  });
});
