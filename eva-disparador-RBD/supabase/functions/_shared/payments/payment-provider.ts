// Contrato de provedor de pagamento da EVA (gateway por empresa).
//
// Trazido de products/super-gestor/packages/integrations/src/payment-provider.ts (congelado) e
// de _shared/gestor/payment-gateway-core.ts, sem dependência do pacote @yatta/domain: os tipos
// de dinheiro e status ficam aqui. O Asaas da MobiMedical NÃO passa por esta interface nesta
// fase (continua no código atual, intocado); ela serve à Paglog (desligada) e ao fake de testes.

export type MoneyCents = bigint;
export type PaymentMethod = "PIX" | "BOLETO";
export type ChargeStatus =
  | "PENDING"
  | "PAID"
  | "SETTLED"
  | "CANCELLED"
  | "EXPIRED"
  | "REFUNDED"
  | "PARTIALLY_REFUNDED";

export interface SplitAllocation {
  recipientCode: string;
  amountCents: MoneyCents;
}

export interface PaymentCustomerInput {
  idempotencyKey: string;
  internalCustomerId: string;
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
  customerId: string;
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

export type PaymentEventType =
  | "CHARGE_CREATED"
  | "CHARGE_PENDING"
  | "PAYMENT_CONFIRMED"
  | "PAYMENT_SETTLED"
  | "CHARGE_EXPIRED"
  | "CHARGE_CANCELLED"
  | "REFUND_CONFIRMED"
  | "CHARGEBACK";

export interface VerifiedPaymentEvent {
  eventId: string;
  eventType: PaymentEventType;
  occurredAt: string;
  externalChargeId: string;
  externalCustomerId?: string;
  amountCents?: MoneyCents;
  payload: Record<string, unknown>;
}

/** Conta que recebeu o evento, dita pelo banco: o corpo não é prova de nada antes de verificado. */
export interface WebhookAccount {
  accountRef: string;
  environment: "sandbox" | "production";
}

export interface WebhookRequest {
  headers: Record<string, string | undefined>;
  rawBody: Uint8Array;
  account?: WebhookAccount;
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
