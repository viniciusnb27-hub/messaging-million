import { addMoney, percentageOf } from "./money.js";
import type { MoneyCents, ProductCode } from "./types.js";

export interface SplitRuleItem {
  recipientCode: string;
  productCode: ProductCode;
  mode: "FIXED" | "PERCENTAGE";
  amountCents?: MoneyCents;
  basisPoints?: number;
  priority: number;
  receivesRemainder: boolean;
}

export interface SplitRule {
  id: string;
  version: number;
  items: SplitRuleItem[];
}

export interface SplitAllocation {
  recipientCode: string;
  productCode: ProductCode;
  amountCents: MoneyCents;
  ruleVersion: number;
}

export function calculateSplit(
  productCode: ProductCode,
  chargeAmountCents: MoneyCents,
  rule: SplitRule,
): SplitAllocation[] {
  if (chargeAmountCents < 0n) throw new Error("Charge amount cannot be negative.");

  const items = rule.items
    .filter((item) => item.productCode === productCode)
    .sort((a, b) => a.priority - b.priority);

  if (items.length === 0) throw new Error(`No split rule for ${productCode}.`);
  if (items.filter((item) => item.receivesRemainder).length !== 1) {
    throw new Error("Exactly one recipient must receive rounding remainder.");
  }

  const allocations = items.map((item) => {
    const amount =
      item.mode === "FIXED"
        ? (item.amountCents ?? 0n)
        : percentageOf(chargeAmountCents, item.basisPoints ?? 0, "DOWN");

    return {
      recipientCode: item.recipientCode,
      productCode: item.productCode,
      amountCents: amount,
      ruleVersion: rule.version,
    };
  });

  const allocated = addMoney(allocations.map((allocation) => allocation.amountCents));
  const remainder = chargeAmountCents - allocated;
  const remainderIndex = items.findIndex((item) => item.receivesRemainder);
  const remainderAllocation = allocations[remainderIndex];

  if (!remainderAllocation) throw new Error("Remainder recipient not found.");
  remainderAllocation.amountCents += remainder;

  const finalTotal = addMoney(allocations.map((allocation) => allocation.amountCents));
  if (finalTotal !== chargeAmountCents) {
    throw new Error("Split does not reconcile with charge total.");
  }
  if (allocations.some((allocation) => allocation.amountCents < 0n)) {
    throw new Error("Split generated negative allocation.");
  }

  return allocations;
}
