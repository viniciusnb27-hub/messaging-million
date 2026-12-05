import type {
  ChargeStatus,
  CommissionStatus,
  ContractStatus,
  OrderStatus,
  SubscriptionStatus,
} from "./types.js";

type TransitionMap<T extends string> = Readonly<Record<T, readonly T[]>>;

const orderTransitions: TransitionMap<OrderStatus> = {
  DRAFT: ["PROPOSAL", "CANCELLED"],
  PROPOSAL: ["AWAITING_CUSTOMER_DATA", "AWAITING_SIGNATURE", "EXPIRED", "CANCELLED"],
  AWAITING_CUSTOMER_DATA: ["AWAITING_SIGNATURE", "EXPIRED", "CANCELLED"],
  AWAITING_SIGNATURE: ["AWAITING_PAYMENT", "REJECTED", "EXPIRED", "CANCELLED"],
  AWAITING_PAYMENT: ["CONFIRMED", "EXPIRED", "CANCELLED"],
  CONFIRMED: ["PARTIALLY_ACTIVE", "ACTIVE", "CANCELLED"],
  PARTIALLY_ACTIVE: ["ACTIVE", "CANCELLED"],
  ACTIVE: ["CANCELLED"],
  EXPIRED: [],
  CANCELLED: [],
  REJECTED: [],
};

const contractTransitions: TransitionMap<ContractStatus> = {
  DRAFT: ["AWAITING_DATA", "AWAITING_SIGNATURE", "CANCELLED"],
  AWAITING_DATA: ["AWAITING_SIGNATURE", "CANCELLED"],
  AWAITING_SIGNATURE: ["SIGNED", "CANCELLED", "EXPIRED"],
  SIGNED: ["AWAITING_FIRST_PAYMENT", "ACTIVE", "CANCELLED"],
  AWAITING_FIRST_PAYMENT: ["ACTIVE", "SUSPENDED", "CANCELLED"],
  ACTIVE: ["SUSPENDED", "CANCELLED", "SUPERSEDED"],
  SUSPENDED: ["ACTIVE", "CANCELLED"],
  CANCELLED: [],
  EXPIRED: [],
  SUPERSEDED: [],
};

const subscriptionTransitions: TransitionMap<SubscriptionStatus> = {
  PENDING_DATA: ["PENDING_SIGNATURE", "CANCELLED"],
  PENDING_SIGNATURE: ["PENDING_PAYMENT", "CANCELLED"],
  PENDING_PAYMENT: ["WAITING_CARENCY", "PROVISIONING", "ACTIVE", "CANCELLED"],
  WAITING_CARENCY: ["ACTIVE", "OVERDUE", "SUSPENDED", "CANCELLED"],
  PROVISIONING: ["ACTIVE", "PROVISIONING_FAILED", "REQUIRES_MANUAL_REVIEW", "CANCELLED"],
  ACTIVE: ["OVERDUE", "SUSPENDED", "CANCELLED"],
  OVERDUE: ["ACTIVE", "SUSPENDED", "CANCELLED"],
  SUSPENDED: ["ACTIVE", "CANCELLED"],
  PROVISIONING_FAILED: ["PROVISIONING", "REQUIRES_MANUAL_REVIEW", "CANCELLED"],
  REQUIRES_MANUAL_REVIEW: ["PROVISIONING", "ACTIVE", "CANCELLED"],
  CANCELLED: [],
};

const chargeTransitions: TransitionMap<ChargeStatus> = {
  CREATED: ["REGISTERED", "FAILED", "CANCELLED"],
  REGISTERED: ["PENDING", "PAID", "FAILED", "CANCELLED"],
  PENDING: ["PAID", "EXPIRED", "FAILED", "CANCELLED"],
  PAID: ["SETTLED", "REFUNDED", "PARTIALLY_REFUNDED", "CHARGEBACK"],
  SETTLED: ["REFUNDED", "PARTIALLY_REFUNDED", "CHARGEBACK"],
  EXPIRED: [],
  CANCELLED: [],
  REFUNDED: [],
  PARTIALLY_REFUNDED: ["REFUNDED", "CHARGEBACK"],
  CHARGEBACK: [],
  FAILED: ["CREATED", "CANCELLED"],
};

const commissionTransitions: TransitionMap<CommissionStatus> = {
  ESTIMATED: ["AWAITING_ELIGIBILITY", "ELIGIBLE", "CANCELLED"],
  AWAITING_ELIGIBILITY: ["ELIGIBLE", "BLOCKED", "CANCELLED", "REVERSED"],
  ELIGIBLE: ["APPROVED", "BLOCKED", "CANCELLED", "REVERSED"],
  APPROVED: ["PAID", "BLOCKED", "REVERSED"],
  PAID: ["REVERSED"],
  BLOCKED: ["ELIGIBLE", "CANCELLED"],
  CANCELLED: [],
  REVERSED: [],
};

function assertTransition<T extends string>(
  map: TransitionMap<T>,
  from: T,
  to: T,
  entity: string,
): void {
  if (!map[from].includes(to)) {
    throw new Error(`Invalid ${entity} transition: ${from} -> ${to}.`);
  }
}

export const transitions = {
  assertOrder: (from: OrderStatus, to: OrderStatus) =>
    assertTransition(orderTransitions, from, to, "order"),
  assertContract: (from: ContractStatus, to: ContractStatus) =>
    assertTransition(contractTransitions, from, to, "contract"),
  assertSubscription: (from: SubscriptionStatus, to: SubscriptionStatus) =>
    assertTransition(subscriptionTransitions, from, to, "subscription"),
  assertCharge: (from: ChargeStatus, to: ChargeStatus) =>
    assertTransition(chargeTransitions, from, to, "charge"),
  assertCommission: (from: CommissionStatus, to: CommissionStatus) =>
    assertTransition(commissionTransitions, from, to, "commission"),
};
