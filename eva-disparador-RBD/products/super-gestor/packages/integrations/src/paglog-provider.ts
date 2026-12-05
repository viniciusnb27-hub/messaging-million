import type {
  ChargeResult,
  CreateChargeInput,
  ExternalCustomer,
  ExternalRecipient,
  PaymentCustomerInput,
  PaymentProvider,
  RecipientInput,
  RefundInput,
  RefundResult,
  Settlement,
  VerifiedPaymentEvent,
  WebhookRequest,
} from "./payment-provider.js";

/**
 * Deliberately not implemented.
 *
 * Implement only after Jean provides official Paglog documentation and sandbox.
 * Never infer endpoint names from this interface.
 */
export class PaglogProvider implements PaymentProvider {
  readonly providerName = "paglog";

  private blocked(method: string): never {
    throw new Error(
      `PaglogProvider.${method} is blocked until official API documentation and sandbox are available.`,
    );
  }

  async createCustomer(_input: PaymentCustomerInput): Promise<ExternalCustomer> {
    return this.blocked("createCustomer");
  }

  async createRecipient(_input: RecipientInput): Promise<ExternalRecipient> {
    return this.blocked("createRecipient");
  }

  async createCharge(_input: CreateChargeInput): Promise<ChargeResult> {
    return this.blocked("createCharge");
  }

  async getCharge(_externalId: string): Promise<ChargeResult> {
    return this.blocked("getCharge");
  }

  async cancelCharge(_externalId: string, _idempotencyKey: string): Promise<ChargeResult> {
    return this.blocked("cancelCharge");
  }

  async refundCharge(_input: RefundInput): Promise<RefundResult> {
    return this.blocked("refundCharge");
  }

  async getSettlements(_input: {
    from: string;
    to: string;
    cursor?: string;
  }): Promise<{ items: Settlement[]; nextCursor?: string }> {
    return this.blocked("getSettlements");
  }

  async verifyWebhook(_request: WebhookRequest): Promise<VerifiedPaymentEvent> {
    return this.blocked("verifyWebhook");
  }
}
