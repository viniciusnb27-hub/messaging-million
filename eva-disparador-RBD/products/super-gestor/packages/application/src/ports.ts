import type {
  CommissionEntry,
  EventEnvelope,
  PricingQuote,
  SplitAllocation,
  UUID,
} from "@yatta/domain";

export interface StoredSalesIntent {
  id: UUID;
  organizationId: UUID;
  externalEventId: string;
  externalLeadId: string;
  sellerId?: UUID;
  interestedProducts: Array<"FUNERAL" | "TELEMEDICINE">;
  status: string;
}

export interface CreateOrderCommand {
  organizationId: UUID;
  salesIntentId?: UUID;
  householdId: UUID;
  sellerId?: UUID;
  offerId: UUID;
  source: "MANUAL" | "EVA" | "PUBLIC_ONBOARDING" | "IMPORT";
  correlationId: UUID;
  quote: PricingQuote;
  items: Array<{
    productId: UUID;
    productVersionId: UUID;
    pricingRuleId: UUID;
    productCode: "FUNERAL" | "TELEMEDICINE";
    firstCycleCents: bigint;
    recurringCents: bigint;
    pricingSnapshot: Record<string, unknown>;
  }>;
}

export interface CreatedOrder {
  id: UUID;
  number: string;
  contractIds: UUID[];
  subscriptionIds: UUID[];
  correlationId: UUID;
}

export interface CreateBillingCommand {
  organizationId: UUID;
  orderId: UUID;
  householdId: UUID;
  dueDate: string;
  method: "PIX" | "BOLETO";
  quote: PricingQuote;
  allocations: SplitAllocation[];
  idempotencyKey: string;
}

export interface CreatedBilling {
  invoiceId: UUID;
  chargeId: UUID;
  chargeAmountCents: bigint;
  idempotencyKey: string;
}

export interface PaymentConfirmationCommand {
  organizationId: UUID;
  provider: string;
  providerEventId: string;
  externalChargeId: string;
  amountCents: bigint;
  paidAt: string;
  rawPayload: Record<string, unknown>;
}

export interface PaymentConfirmationResult {
  duplicate: boolean;
  chargeId?: UUID;
  orderId?: UUID;
  newlyActiveSubscriptionIds: UUID[];
  commissions: CommissionEntry[];
  events: EventEnvelope[];
}

export interface PlatformCommandStore {
  receiveSalesIntent(input: {
    organizationId: UUID;
    externalEventId: string;
    externalLeadId: string;
    externalSellerId: string;
    externalCampaignId?: string;
    customerName: string;
    customerContactMasked: string;
    encryptedCustomerContact: string;
    interestedProducts: Array<"FUNERAL" | "TELEMEDICINE">;
    metadata: Record<string, unknown>;
  }): Promise<{ duplicate: boolean; intent: StoredSalesIntent }>;

  createOrder(input: CreateOrderCommand): Promise<CreatedOrder>;

  createBilling(input: CreateBillingCommand): Promise<CreatedBilling>;

  attachExternalCharge(input: {
    organizationId: UUID;
    chargeId: UUID;
    externalChargeId: string;
    externalCustomerId?: string;
    paymentUrlCiphertext?: string;
    pixCopyPasteCiphertext?: string;
    boletoBarcodeCiphertext?: string;
    providerPayload: Record<string, unknown>;
  }): Promise<void>;

  recordPaymentConfirmation(input: PaymentConfirmationCommand): Promise<PaymentConfirmationResult>;

  storeSignatureEnvelope(input: {
    organizationId: UUID;
    contractId: UUID;
    provider: string;
    externalId: string;
    idempotencyKey: string;
    status: string;
    signingUrlCiphertext?: string;
    providerPayload: Record<string, unknown>;
  }): Promise<UUID>;

  markContractSigned(input: {
    organizationId: UUID;
    externalEnvelopeId: string;
    signedAt: string;
    providerEventId: string;
    payload: Record<string, unknown>;
  }): Promise<{
    contractId: UUID;
    orderId?: UUID;
    agreementId?: UUID;
    correlationId: UUID;
    duplicate: boolean;
    vertical?: "PLANS_BENEFITS" | "ASSET_RECEIVABLES";
  }>;

  recordTelemedicineProvisioning(input: {
    organizationId: UUID;
    subscriptionMemberId: UUID;
    provider: string;
    externalId: string;
    idempotencyKey: string;
    status: string;
    firstAccessUrlCiphertext?: string;
    providerPayload: Record<string, unknown>;
  }): Promise<void>;

  enqueueEvents(events: EventEnvelope[]): Promise<void>;
}

export interface PlatformQueryStore {
  getOrderContext(orderId: UUID): Promise<{
    organizationId: UUID;
    householdId: UUID;
    customerId: UUID;
    contractIds: UUID[];
    correlationId: UUID;
    quote: PricingQuote;
    splitAllocations: SplitAllocation[];
  }>;

  listTelemedicineMembers(orderId: UUID): Promise<
    Array<{
      subscriptionId: UUID;
      subscriptionMemberId: UUID;
      personId: UUID;
      fullName: string;
      cpfToken?: string;
    }>
  >;
}

export interface DataProtector {
  encrypt(value: Record<string, unknown>): Promise<string>;
  hash(value: string): Promise<string>;
  maskPhone(value: string): string;
}
