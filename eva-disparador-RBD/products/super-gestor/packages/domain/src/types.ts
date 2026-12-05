export type UUID = string;
export type ISODateTime = string;
export type ISODate = string;
export type MoneyCents = bigint;

export const PRODUCT_CODES = ["FUNERAL", "TELEMEDICINE"] as const;
export type ProductCode = (typeof PRODUCT_CODES)[number];

export const OFFER_CODES = ["FUNERAL_ONLY", "TELEMEDICINE_ONLY", "COMBO"] as const;
export type OfferCode = (typeof OFFER_CODES)[number];

export const PERSON_ROLES = [
  "CONTRACTING_PARTY",
  "PRIMARY_HOLDER",
  "SECONDARY_HOLDER",
  "DEPENDENT",
  "FINANCIAL_RESPONSIBLE",
  "SIGNER",
  "TELEMEDICINE_BENEFICIARY",
] as const;
export type PersonRole = (typeof PERSON_ROLES)[number];

export const PRICING_COMPONENT_TYPES = [
  "ONE_TIME_FIXED",
  "ONE_TIME_PER_PERSON",
  "INSTALLMENT_PER_PERSON",
  "RECURRING_FIXED",
  "RECURRING_PER_PERSON",
  "RECURRING_PERCENTAGE_OF_BASE",
  "ADDON_FIXED",
  "ADDON_PER_PERSON",
  "DISCOUNT_FIXED",
  "DISCOUNT_PERCENTAGE",
] as const;
export type PricingComponentType = (typeof PRICING_COMPONENT_TYPES)[number];

export const ORDER_STATUSES = [
  "DRAFT",
  "PROPOSAL",
  "AWAITING_CUSTOMER_DATA",
  "AWAITING_SIGNATURE",
  "AWAITING_PAYMENT",
  "CONFIRMED",
  "PARTIALLY_ACTIVE",
  "ACTIVE",
  "EXPIRED",
  "CANCELLED",
  "REJECTED",
] as const;
export type OrderStatus = (typeof ORDER_STATUSES)[number];

export const CONTRACT_STATUSES = [
  "DRAFT",
  "AWAITING_DATA",
  "AWAITING_SIGNATURE",
  "SIGNED",
  "AWAITING_FIRST_PAYMENT",
  "ACTIVE",
  "SUSPENDED",
  "CANCELLED",
  "EXPIRED",
  "SUPERSEDED",
] as const;
export type ContractStatus = (typeof CONTRACT_STATUSES)[number];

export const SUBSCRIPTION_STATUSES = [
  "PENDING_DATA",
  "PENDING_SIGNATURE",
  "PENDING_PAYMENT",
  "WAITING_CARENCY",
  "PROVISIONING",
  "ACTIVE",
  "OVERDUE",
  "SUSPENDED",
  "PROVISIONING_FAILED",
  "REQUIRES_MANUAL_REVIEW",
  "CANCELLED",
] as const;
export type SubscriptionStatus = (typeof SUBSCRIPTION_STATUSES)[number];

export const CHARGE_STATUSES = [
  "CREATED",
  "REGISTERED",
  "PENDING",
  "PAID",
  "SETTLED",
  "EXPIRED",
  "CANCELLED",
  "REFUNDED",
  "PARTIALLY_REFUNDED",
  "CHARGEBACK",
  "FAILED",
] as const;
export type ChargeStatus = (typeof CHARGE_STATUSES)[number];

export const COMMISSION_STATUSES = [
  "ESTIMATED",
  "AWAITING_ELIGIBILITY",
  "ELIGIBLE",
  "APPROVED",
  "PAID",
  "BLOCKED",
  "CANCELLED",
  "REVERSED",
] as const;
export type CommissionStatus = (typeof COMMISSION_STATUSES)[number];

export interface BeneficiaryInput {
  personId: UUID;
  roles: PersonRole[];
  relationship?: string;
  billable: boolean;
  funeralCovered: boolean;
  telemedicineCovered: boolean;
}

export interface RecipientAllocation {
  recipientCode: string;
  amountCents: MoneyCents;
  productCode: ProductCode;
  ruleVersion: number;
}

export interface AuditContext {
  actorId?: UUID;
  organizationId: UUID;
  requestId: string;
  source: "WEB" | "EVA" | "PAGLOG" | "MOBIMEDICAL" | "SIGNATURE" | "SYSTEM";
}
