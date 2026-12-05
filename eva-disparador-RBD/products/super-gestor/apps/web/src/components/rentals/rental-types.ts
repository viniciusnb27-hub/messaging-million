import type {
  BlockSource,
  DepositAction,
  ExcessMileageMode,
  RentalChargeKind,
} from "./rental-rules";

export type RentalOperationalStatus =
  "AWAITING_DELIVERY" | "ON_RENT" | "SETTLEMENT_PENDING" | "CLOSED";

export type RentalInspectionKind = "DELIVERY" | "RETURN" | "SWAP_OUT" | "SWAP_IN" | "PERIODIC";

export type DamageSeverity = "LOW" | "MEDIUM" | "HIGH";

export interface RentalDamage {
  area: string;
  description: string;
  severity: DamageSeverity;
  estimatedCostCents?: string;
}

export interface RentalPhoto {
  id: string;
  caption: string | null;
  status: "PENDING_UPLOAD" | "UPLOADED";
  url?: string;
}

export interface RentalInspection {
  id: string;
  assetId: string;
  vehicle: string;
  kind: RentalInspectionKind;
  performedAt: string;
  mileage: number;
  fuelLevelEighths: number;
  damages: RentalDamage[];
  notes: string | null;
  photos: RentalPhoto[];
}

export interface RentalCharge {
  id: string;
  sequence: number;
  kind: RentalChargeKind;
  periodIndex: number | null;
  periodStart: string | null;
  periodEnd: string | null;
  description: string;
  dueDate: string;
  originalAmountCents: bigint;
  paidAmountCents: bigint;
  updatedAmountCents: bigint;
  status: string;
  hasInvoice: boolean;
  paidAt: string | null;
  daysLate: number;
}

export interface RentalTrafficFine {
  id: string;
  noticeNumber: string;
  infractionAt: string;
  description: string;
  location: string | null;
  vehicle: string;
  amountCents: bigint;
  chargedAmountCents: bigint;
  status: string;
  installmentId: string | null;
  dueDate: string | null;
}

export interface RentalSwap {
  id: string;
  swappedAt: string;
  fromVehicle: string;
  toVehicle: string;
  reason: string;
  previousWeeklyAmountCents: bigint;
  newWeeklyAmountCents: bigint;
}

export interface RentalReading {
  id: string;
  assetId: string;
  kind: "DELIVERY" | "CHECKPOINT" | "SWAP_OUT" | "SWAP_IN" | "RETURN";
  mileage: number;
  readAt: string;
}

export interface RentalTimelineEvent {
  id: string;
  type: string;
  summary: string;
  occurredAt: string;
}

export interface RentalSettlement {
  returnedAt: string;
  depositAction: DepositAction;
  closingChargesCents: bigint;
  openBalanceBeforeOffsetCents: bigint;
  depositPaidCents: bigint;
  depositAppliedCents: bigint;
  depositRetainedCents: bigint;
  depositRefundCents: bigint;
  remainingDueCents: bigint;
  status: "PENDING_PAYMENT" | "SETTLED";
  warnings: string[];
}

export interface RentalDeposit {
  status: "NONE" | "NOT_CHARGED" | "CHARGED" | "SETTLED" | "CANCELLED";
  amountCents: bigint;
  paidCents: bigint;
  appliedCents: bigint;
  retainedCents: bigint;
  refundCents: bigint;
  refundStatus: "NOT_APPLICABLE" | "ON_HOLD" | "PENDING" | "DONE";
  refundedAt: string | null;
}

export interface RentalDetail {
  id: string;
  number: string;
  agreementStatus: string;
  startsAt: string;
  endsAt: string | null;
  firstDueDate: string;
  driver: string;
  driverContact: string | null;
  rideHailingPlatform: string | null;
  assetId: string;
  vehicle: string;
  plateMasked: string | null;
  currentMileage: number;
  startMileage: number;
  weeklyAmountCents: bigint;
  mileageLimitPerPeriod: number | null;
  excessMileageAmountCents: bigint | null;
  trafficFineResponsibility: string;
  weeksAhead: number;
  blockAfterDaysLate: number;
  excessMileageMode: ExcessMileageMode;
  fuelChargePerEighthCents: bigint;
  operationalStatus: RentalOperationalStatus;
  deliveredAt: string | null;
  returnedAt: string | null;
  closedAt: string | null;
  isBlocked: boolean;
  blockSource: BlockSource | null;
  blockedAt: string | null;
  blockReason: string | null;
  /** Desbloqueio manual: atrasos de vencimentos anteriores não bloqueiam de novo. */
  manualUnblockAt: string | null;
  deposit: RentalDeposit;
  openBalanceCents: bigint;
  overdueBalanceCents: bigint;
  daysLate: number;
}

export interface AvailableVehicle {
  id: string;
  name: string;
  mileage: number;
}

export interface RentalOperationView {
  detail: RentalDetail;
  charges: RentalCharge[];
  inspections: RentalInspection[];
  fines: RentalTrafficFine[];
  swaps: RentalSwap[];
  readings: RentalReading[];
  timeline: RentalTimelineEvent[];
  settlement: RentalSettlement | null;
  availableVehicles: AvailableVehicle[];
  /** Última leitura já apurada para excedente de km (null = nenhuma). */
  billedThroughReadingId: string | null;
  /** Km de excedente já cobrados no contrato. */
  billedExcessKm: number;
}

/** Ações aceitas pela Edge Function `rental-operations`. */
export type RentalOperationAction =
  | "generate-charges"
  | "update-settings"
  | "record-delivery"
  | "record-inspection"
  | "record-mileage"
  | "request-photo-upload"
  | "confirm-photo-upload"
  | "photo-urls"
  | "charge-deposit"
  | "confirm-deposit-refund"
  | "add-charge"
  | "register-traffic-fine"
  | "update-traffic-fine"
  | "set-block"
  | "swap-vehicle"
  | "close-rental"
  | "run-schedule";
