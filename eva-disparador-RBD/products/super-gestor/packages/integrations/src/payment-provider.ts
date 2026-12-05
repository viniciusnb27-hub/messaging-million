import type { ChargeStatus, MoneyCents, SplitAllocation, UUID } from "@yatta/domain";

export type PaymentMethod = "PIX" | "BOLETO";

export interface PaymentCustomerInput {
  idempotencyKey: string;
  internalCustomerId: UUID;
  name: string;
  cpfToken: string;
  email?: string;
  phone?: string;
  metadata: Record<string, string>;
}

export interface ExternalCustomer {
  externalId: string;
  status: "ACTIVE" | "PENDING_REVIEW" | "REJECTED";
}

export interface RecipientInput {
  idempotencyKey: string;
  recipientCode: string;
  legalName: string;
  taxIdToken: string;
  bankAccountToken?: string;
  metadata: Record<string, string>;
}

export interface ExternalRecipient {
  externalId: string;
  status: "PENDING_KYC" | "ACTIVE" | "REJECTED" | "SUSPENDED";
}

export interface CreateChargeInput {
  idempotencyKey: string;
  customerId: UUID;
  externalCustomerId?: string;
  amountCents: MoneyCents;
  method: PaymentMethod;
  dueDate: string;
  description?: string;
  allocations: SplitAllocation[];
  metadata: Record<string, string>;
}

export interface ChargeResult {
  externalId: string;
  status: ChargeStatus;
  amountCents: MoneyCents;
  method: PaymentMethod;
  dueDate: string;
  paymentUrl: string;
  pixCopyPaste?: string;
  boletoBarcode?: string;
  raw: Record<string, unknown>;
}

export interface RefundInput {
  idempotencyKey: string;
  externalChargeId: string;
  amountCents: MoneyCents;
  reason: string;
}

export interface RefundResult {
  externalId: string;
  status: "PENDING" | "COMPLETED" | "FAILED";
  amountCents: MoneyCents;
  raw: Record<string, unknown>;
}

export interface Settlement {
  externalId: string;
  chargeExternalId: string;
  recipientExternalId: string;
  amountCents: MoneyCents;
  status: "PENDING" | "SETTLED" | "REVERSED";
  settledAt?: string;
}

export interface VerifiedPaymentEvent {
  eventId: string;
  eventType:
    | "CHARGE_CREATED"
    | "CHARGE_PENDING"
    | "PAYMENT_CONFIRMED"
    | "PAYMENT_SETTLED"
    | "CHARGE_EXPIRED"
    | "CHARGE_CANCELLED"
    | "REFUND_CONFIRMED"
    | "CHARGEBACK";
  occurredAt: string;
  externalChargeId: string;
  externalCustomerId?: string;
  amountCents?: MoneyCents;
  payload: Record<string, unknown>;
}

export interface WebhookRequest {
  headers: Record<string, string | undefined>;
  rawBody: Uint8Array;
}

export interface PaymentProvider {
  readonly providerName: string;
  createCustomer(input: PaymentCustomerInput): Promise<ExternalCustomer>;
  createRecipient(input: RecipientInput): Promise<ExternalRecipient>;
  createCharge(input: CreateChargeInput): Promise<ChargeResult>;
  getCharge(externalId: string): Promise<ChargeResult>;
  cancelCharge(externalId: string, idempotencyKey: string): Promise<ChargeResult>;
  refundCharge(input: RefundInput): Promise<RefundResult>;
  getSettlements(input: {
    from: string;
    to: string;
    cursor?: string;
  }): Promise<{ items: Settlement[]; nextCursor?: string }>;
  verifyWebhook(request: WebhookRequest): Promise<VerifiedPaymentEvent>;
}
