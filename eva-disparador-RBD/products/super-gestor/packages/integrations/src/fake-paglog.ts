import { createHmac, timingSafeEqual } from "node:crypto";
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

function json<T>(body: Uint8Array): T {
  return JSON.parse(new TextDecoder().decode(body)) as T;
}

function secureEqual(left: string, right: string): boolean {
  const a = Buffer.from(left);
  const b = Buffer.from(right);
  return a.length === b.length && timingSafeEqual(a, b);
}

export class FakePaglogProvider implements PaymentProvider {
  readonly providerName = "fake-paglog";
  private readonly customers = new Map<string, ExternalCustomer>();
  private readonly recipients = new Map<string, ExternalRecipient>();
  private readonly charges = new Map<string, ChargeResult>();
  private readonly idempotency = new Map<string, unknown>();

  constructor(private readonly webhookSecret = "fake-paglog-secret") {}

  async createCustomer(input: PaymentCustomerInput): Promise<ExternalCustomer> {
    const cached = this.idempotency.get(input.idempotencyKey);
    if (cached) return cached as ExternalCustomer;

    const result: ExternalCustomer = {
      externalId: `fake_customer_${crypto.randomUUID()}`,
      status: "ACTIVE",
    };
    this.customers.set(result.externalId, result);
    this.idempotency.set(input.idempotencyKey, result);
    return result;
  }

  async createRecipient(input: RecipientInput): Promise<ExternalRecipient> {
    const cached = this.idempotency.get(input.idempotencyKey);
    if (cached) return cached as ExternalRecipient;

    const result: ExternalRecipient = {
      externalId: `fake_recipient_${crypto.randomUUID()}`,
      status: "ACTIVE",
    };
    this.recipients.set(result.externalId, result);
    this.idempotency.set(input.idempotencyKey, result);
    return result;
  }

  async createCharge(input: CreateChargeInput): Promise<ChargeResult> {
    const cached = this.idempotency.get(input.idempotencyKey);
    if (cached) return cached as ChargeResult;

    const allocated = input.allocations.reduce(
      (sum, allocation) => sum + allocation.amountCents,
      0n,
    );
    if (allocated !== input.amountCents) {
      throw new Error("Fake Paglog rejected split that does not reconcile.");
    }

    const externalId = `fake_charge_${crypto.randomUUID()}`;
    const result: ChargeResult = {
      externalId,
      status: "PENDING",
      amountCents: input.amountCents,
      method: input.method,
      dueDate: input.dueDate,
      paymentUrl: `http://localhost:8787/mock-pay/${externalId}`,
      raw: {
        fake: true,
        metadata: input.metadata,
        allocations: input.allocations.map((allocation) => ({
          ...allocation,
          amountCents: allocation.amountCents.toString(),
        })),
      },
    };

    if (input.method === "PIX") {
      result.pixCopyPaste = `000201FAKE${externalId}`;
    } else {
      result.boletoBarcode = `34191${externalId.replace(/\D/g, "").padEnd(39, "0").slice(0, 39)}`;
    }

    this.charges.set(externalId, result);
    this.idempotency.set(input.idempotencyKey, result);
    return result;
  }

  async getCharge(externalId: string): Promise<ChargeResult> {
    const charge = this.charges.get(externalId);
    if (!charge) throw new Error("Fake charge not found.");
    return charge;
  }

  async cancelCharge(externalId: string): Promise<ChargeResult> {
    const charge = await this.getCharge(externalId);
    if (charge.status === "PAID" || charge.status === "SETTLED") {
      throw new Error("Paid charge cannot be cancelled.");
    }
    const updated: ChargeResult = { ...charge, status: "CANCELLED" };
    this.charges.set(externalId, updated);
    return updated;
  }

  async refundCharge(input: RefundInput): Promise<RefundResult> {
    const cached = this.idempotency.get(input.idempotencyKey);
    if (cached) return cached as RefundResult;

    const charge = await this.getCharge(input.externalChargeId);
    if (input.amountCents <= 0n || input.amountCents > charge.amountCents) {
      throw new Error("Invalid refund amount.");
    }

    const result: RefundResult = {
      externalId: `fake_refund_${crypto.randomUUID()}`,
      status: "COMPLETED",
      amountCents: input.amountCents,
      raw: { fake: true, reason: input.reason },
    };
    const updated: ChargeResult = {
      ...charge,
      status: input.amountCents === charge.amountCents ? "REFUNDED" : "PARTIALLY_REFUNDED",
    };
    this.charges.set(charge.externalId, updated);
    this.idempotency.set(input.idempotencyKey, result);
    return result;
  }

  async getSettlements(): Promise<{ items: Settlement[] }> {
    const items: Settlement[] = [];
    for (const charge of this.charges.values()) {
      if (charge.status !== "SETTLED") continue;
      items.push({
        externalId: `fake_settlement_${charge.externalId}`,
        chargeExternalId: charge.externalId,
        recipientExternalId: "fake_recipient_default",
        amountCents: charge.amountCents,
        status: "SETTLED",
        settledAt: new Date().toISOString(),
      });
    }
    return { items };
  }

  markPaid(externalId: string, settle = false): ChargeResult {
    const charge = this.charges.get(externalId);
    if (!charge) throw new Error("Fake charge not found.");
    const updated: ChargeResult = {
      ...charge,
      status: settle ? "SETTLED" : "PAID",
    };
    this.charges.set(externalId, updated);
    return updated;
  }

  signWebhook(payload: Record<string, unknown>): {
    body: Uint8Array;
    signature: string;
  } {
    const body = new TextEncoder().encode(JSON.stringify(payload));
    const signature = createHmac("sha256", this.webhookSecret).update(body).digest("hex");
    return { body, signature };
  }

  async verifyWebhook(request: WebhookRequest): Promise<VerifiedPaymentEvent> {
    const signature = request.headers["x-fake-paglog-signature"];
    if (!signature) throw new Error("Missing fake Paglog signature.");

    const expected = createHmac("sha256", this.webhookSecret).update(request.rawBody).digest("hex");
    if (!secureEqual(signature, expected)) throw new Error("Invalid fake Paglog signature.");

    const payload = json<{
      id: string;
      type: VerifiedPaymentEvent["eventType"];
      occurredAt: string;
      chargeId: string;
      customerId?: string;
      amountCents?: string;
    }>(request.rawBody);

    return {
      eventId: payload.id,
      eventType: payload.type,
      occurredAt: payload.occurredAt,
      externalChargeId: payload.chargeId,
      payload,
      ...(payload.customerId ? { externalCustomerId: payload.customerId } : {}),
      ...(payload.amountCents ? { amountCents: BigInt(payload.amountCents) } : {}),
    };
  }
}
