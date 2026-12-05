import {
  buildFinalSettlement,
  calculateExcessMileage,
  daysBetween,
  drivenKm,
  fuelShortfallCents,
  isFutureRentPeriod,
  type DepositAction,
  type ExcessMileageResult,
  type FinalSettlementResult,
} from "./rental-rules";
import type { RentalCharge, RentalOperationView } from "./rental-types";

export interface ClosePreviewInput {
  returnDate: string;
  mileage: number;
  fuelLevelEighths: number;
  extraChargesCents: bigint[];
  depositAction: DepositAction;
}

export interface ClosePreview {
  excess: ExcessMileageResult;
  fuelChargeCents: bigint;
  extraChargesCents: bigint;
  cancelledFutureRent: number;
  depositPaidCents: bigint;
  settlement: FinalSettlementResult;
}

function isOpen(charge: RentalCharge): boolean {
  return (
    !["PAID", "CANCELLED", "RENEGOTIATED"].includes(charge.status) &&
    charge.paidAmountCents < charge.originalAmountCents
  );
}

/** Prévia do excedente de km a cobrar numa nova leitura (regra cumulativa). */
export function previewExcessMileage(
  view: RentalOperationView,
  mileage: number,
  readDate: string,
): ExcessMileageResult {
  const readings = [
    ...view.readings,
    {
      id: "nova",
      assetId: view.detail.assetId,
      kind: "RETURN" as const,
      mileage,
      readAt: readDate,
    },
  ];
  const first = readings[0];
  return calculateExcessMileage({
    drivenKm: readings.length < 2 ? 0 : drivenKm(readings),
    daysSinceFirstReading: first
      ? Math.max(daysBetween(first.readAt.slice(0, 10), readDate), 0)
      : 0,
    alreadyBilledKm: view.billedExcessKm,
    limitPerPeriod: view.detail.mileageLimitPerPeriod,
    centsPerKm: view.detail.excessMileageAmountCents,
  });
}

/** Prévia do acerto final com as mesmas regras de `command_rental_close`. */
export function previewClose(view: RentalOperationView, input: ClosePreviewInput): ClosePreview {
  const excess = previewExcessMileage(view, input.mileage, input.returnDate);
  const delivered = view.inspections.find(
    (inspection) =>
      inspection.assetId === view.detail.assetId &&
      (inspection.kind === "DELIVERY" || inspection.kind === "SWAP_IN"),
  );
  const fuelChargeCents = fuelShortfallCents(
    delivered?.fuelLevelEighths ?? input.fuelLevelEighths,
    input.fuelLevelEighths,
    view.detail.fuelChargePerEighthCents,
  );
  const extraChargesCents = input.extraChargesCents.reduce((total, value) => total + value, 0n);

  const cancelled = view.charges.filter(
    (charge) =>
      charge.kind === "RENT" &&
      charge.periodStart !== null &&
      isFutureRentPeriod(charge.periodStart, input.returnDate) &&
      charge.paidAmountCents === 0n &&
      !charge.hasInvoice &&
      isOpen(charge),
  );
  const cancelledIds = new Set(cancelled.map((charge) => charge.id));
  const depositPaidCents = view.charges
    .filter((charge) => charge.kind === "SECURITY_DEPOSIT")
    .reduce((total, charge) => total + charge.paidAmountCents, 0n);

  const nextSequence = Math.max(0, ...view.charges.map((charge) => charge.sequence)) + 1;
  const closing = [excess.amountCents, fuelChargeCents, ...input.extraChargesCents]
    .filter((value) => value > 0n)
    .map((value, index) => ({
      id: `fechamento-${index}`,
      kind: "OTHER" as const,
      dueDate: input.returnDate,
      sequence: nextSequence + index,
      balanceCents: value,
      hasInvoice: false,
    }));

  const settlement = buildFinalSettlement({
    openItems: [
      ...view.charges
        .filter((charge) => isOpen(charge) && !cancelledIds.has(charge.id))
        .map((charge) => ({
          id: charge.id,
          kind: charge.kind,
          dueDate: charge.dueDate,
          sequence: charge.sequence,
          balanceCents: charge.originalAmountCents - charge.paidAmountCents,
          hasInvoice: charge.hasInvoice,
        })),
      ...closing,
    ],
    depositPaidCents,
    depositAction: input.depositAction,
  });

  return {
    excess,
    fuelChargeCents,
    extraChargesCents,
    cancelledFutureRent: cancelled.length,
    depositPaidCents,
    settlement,
  };
}
