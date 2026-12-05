// PREBUILD ONLY - candidate contracts for EVA multiproduct foundation.
// Promote into runtime only after reconciling with existing V11 types and API conventions.

export const EVA_PRODUCT_CODES = ["MOBIMEDICAL", "CARDAPIO_DIGITAL", "FREEMOBI"] as const;
export type EvaProductCode = (typeof EVA_PRODUCT_CODES)[number];

export type EvaProductStatus = "planned" | "active" | "suspended" | "retired";
export type EvaProductLaunchMode = "internal" | "handoff" | "external";

export type EvaProductDescriptor = {
  id: string;
  code: EvaProductCode | string;
  name: string;
  status: EvaProductStatus;
  launchMode: EvaProductLaunchMode;
  launchHost?: string | null;
  launchPath?: string | null;
  salesEnabled: boolean;
  billingEnabled: boolean;
  commissionEnabled: boolean;
  academyEnabled: boolean;
};

export type EvaProductAccess = {
  productId: string;
  productCode: EvaProductCode | string;
  accessStatus: "disabled" | "enabled" | "suspended";
  canOpen: boolean;
  canSell: boolean;
  canManage: boolean;
};

export type ProductContext = {
  empresaId: string;
  productId: string;
  productCode: EvaProductCode | string;
  tenantId?: string | null;
  businessUnitId?: string | null;
  legalEntityId?: string | null;
};

export type EvaProductReadiness = {
  product: EvaProductDescriptor;
  access: EvaProductAccess | null;
  legalEntityConfigured: boolean;
  financeReady: boolean;
  launchReady: boolean;
  externalEffectsEnabled: boolean;
  blockers: string[];
};

export type ProductHandoffRequest = {
  productCode: EvaProductCode | string;
};

export type ProductHandoffResponse = {
  targetUrl: string;
  expiresAt: string;
  correlationId: string;
};

export const PAYMENT_PURPOSES = [
  "FOOD_ORDER",
  "SAAS_SUBSCRIPTION",
  "PLAN_UPGRADE",
  "ADDON",
  "MANUAL_INVOICE",
  "OTHER",
] as const;
export type PaymentPurpose = (typeof PAYMENT_PURPOSES)[number];

export type EvaPaymentIntentDraft = {
  empresaId: string;
  productId: string;
  tenantId?: string | null;
  restaurantId?: string | null;
  orderId?: string | null;
  customerId?: string | null;
  amountCents: number;
  currency: "BRL";
  purpose: PaymentPurpose;
  idempotencyKey: string;
  correlationId: string;
};

export type EvaIntegrationEvent<TPayload = unknown> = {
  eventId: string;
  eventType: string;
  eventVersion: 1;
  source: "EVA" | "CARDAPIO" | "MOBIMEDICAL" | "FREEMOBI" | string;
  empresaId: string;
  productId: string;
  tenantId?: string | null;
  correlationId: string;
  idempotencyKey: string;
  occurredAt: string;
  payload: TPayload;
};

export const CARDAPIO_EVENT_TYPES = [
  "cardapio.restaurant.created",
  "cardapio.restaurant.activated",
  "cardapio.order.created",
  "cardapio.order.cancelled",
  "cardapio.order.completed",
  "cardapio.payment.requested",
  "cardapio.refund.requested",
  "cardapio.settlement.imported",
] as const;

export const EVA_FINANCE_EVENT_TYPES = [
  "eva.payment.created",
  "eva.payment.confirmed",
  "eva.payment.failed",
  "eva.payment.refunded",
  "eva.subscription.activated",
  "eva.subscription.suspended",
  "eva.subscription.cancelled",
  "eva.entitlement.changed",
] as const;
