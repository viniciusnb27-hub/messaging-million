import { percentageOf } from "./money.js";
import type { CommissionStatus, MoneyCents, ProductCode } from "./types.js";

export interface CommissionRule {
  id: string;
  version: number;
  productCode: ProductCode;
  mode: "FIXED" | "PERCENTAGE";
  fixedAmountCents?: MoneyCents;
  basisPoints?: number;
  basis: "FIRST_PAYMENT" | "PAID_ORDER_ITEM";
  validationDays: number;
  reverseOnRefund: boolean;
  active: boolean;
}

export interface CommissionEntry {
  id: string;
  sellerId: string;
  orderItemId: string;
  paymentId: string;
  productCode: ProductCode;
  amountCents: MoneyCents;
  status: CommissionStatus;
  eligibleAt: string;
  ruleSnapshot: {
    ruleId: string;
    version: number;
    mode: CommissionRule["mode"];
    basis: CommissionRule["basis"];
    fixedAmountCents?: string;
    basisPoints?: number;
    reverseOnRefund: boolean;
  };
}

export function calculateCommission(
  rule: CommissionRule,
  input: {
    id: string;
    sellerId: string;
    orderItemId: string;
    paymentId: string;
    paidAmountCents: MoneyCents;
    paidAt: Date;
  },
): CommissionEntry {
  if (!rule.active) throw new Error("Commission rule is inactive.");
  if (input.paidAmountCents < 0n) throw new Error("Paid amount cannot be negative.");

  const amount =
    rule.mode === "FIXED"
      ? (rule.fixedAmountCents ?? 0n)
      : percentageOf(input.paidAmountCents, rule.basisPoints ?? 0);

  const eligibleAt = new Date(input.paidAt);
  eligibleAt.setUTCDate(eligibleAt.getUTCDate() + rule.validationDays);

  const snapshot: CommissionEntry["ruleSnapshot"] = {
    ruleId: rule.id,
    version: rule.version,
    mode: rule.mode,
    basis: rule.basis,
    reverseOnRefund: rule.reverseOnRefund,
  };
  if (rule.fixedAmountCents !== undefined) {
    snapshot.fixedAmountCents = rule.fixedAmountCents.toString();
  }
  if (rule.basisPoints !== undefined) {
    snapshot.basisPoints = rule.basisPoints;
  }

  return {
    id: input.id,
    sellerId: input.sellerId,
    orderItemId: input.orderItemId,
    paymentId: input.paymentId,
    productCode: rule.productCode,
    amountCents: amount,
    status: rule.validationDays === 0 ? "ELIGIBLE" : "AWAITING_ELIGIBILITY",
    eligibleAt: eligibleAt.toISOString(),
    ruleSnapshot: snapshot,
  };
}

export function reverseCommission(original: CommissionEntry, reversalId: string): CommissionEntry {
  if (!original.ruleSnapshot.reverseOnRefund) {
    throw new Error("Rule does not allow automatic reversal.");
  }
  return {
    ...original,
    id: reversalId,
    amountCents: -original.amountCents,
    status: "REVERSED",
    eligibleAt: new Date().toISOString(),
  };
}
