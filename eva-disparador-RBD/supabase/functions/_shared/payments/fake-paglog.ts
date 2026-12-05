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
} from "./payment-provider.ts";

// Paglog de mentira, só para testes (nunca registrado em produção). Mesmo comportamento do
// fake do Super Gestor (congelado), com Web Crypto no lugar de node:crypto para rodar no Deno.

const hex = (buffer: ArrayBuffer) =>
  Array.from(new Uint8Array(buffer), (byte) => byte.toString(16).padStart(2, "0")).join("");

function secureEqual(left: string, right: string): boolean {
  if (left.length !== right.length) return false;
  let mismatch = 0;
  for (let index = 0; index < left.length; index += 1) {
    mismatch |= left.charCodeAt(index) ^ right.charCodeAt(index);
  }
  return mismatch === 0;
}

async function hmacHex(secret: string, body: Uint8Array): Promise<string> {
  const key = await crypto.subtle.importKey(
    "raw",
    new TextEncoder().encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  return hex(await crypto.subtle.sign("HMAC", key, new Uint8Array(body)));
}

export class FakePaglogProvider implements PaymentProvider {
  readonly providerName = "fake-paglog";
  private readonly charges = new Map<string, ChargeResult>();
  private readonly idempotency = new Map<string, unknown>();

  constructor(private readonly webhookSecret = "fake-paglog-secret") {}

  private cached<T>(key: string): T | undefined {
    return this.idempotency.get(key) as T | undefined;
  }

  async createCustomer(input: PaymentCustomerInput): Promise<ExternalCustomer> {
    const cached = this.cached<ExternalCustomer>(input.idempotencyKey);
    if (cached) return cached;
    const result: ExternalCustomer = {
      externalId: `fake_customer_${crypto.randomUUID()}`,
      status: "ACTIVE",
    };
    this.idempotency.set(input.idempotencyKey, result);
    return result;
  }

  async createRecipient(input: RecipientInput): Promise<ExternalRecipient> {
    const cached = this.cached<ExternalRecipient>(input.idempotencyKey);
    if (cached) return cached;
    const result: ExternalRecipient = {
      externalId: `fake_recipient_${crypto.randomUUID()}`,
      status: "ACTIVE",
    };
    this.idempotency.set(input.idempotencyKey, result);
    return result;
  }

  async createCharge(input: CreateChargeInput): Promise<ChargeResult> {
    const cached = this.cached<ChargeResult>(input.idempotencyKey);
    if (cached) return cached;

    const allocated = input.allocations.reduce((sum, item) => sum + item.amountCents, 0n);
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
        allocations: input.allocations.map((item) => ({
          ...item,
          amountCents: item.amountCents.toString(),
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
    const cached = this.cached<RefundResult>(input.idempotencyKey);
    if (cached) return cached;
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
    this.charges.set(charge.externalId, {
      ...charge,
      status: input.amountCents === charge.amountCents ? "REFUNDED" : "PARTIALLY_REFUNDED",
    });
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
    const updated: ChargeResult = { ...charge, status: settle ? "SETTLED" : "PAID" };
    this.charges.set(externalId, updated);
    return updated;
  }

  async signWebhook(
    payload: Record<string, unknown>,
  ): Promise<{ body: Uint8Array; signature: string }> {
    const body = new TextEncoder().encode(JSON.stringify(payload));
    return { body, signature: await hmacHex(this.webhookSecret, body) };
  }

  async verifyWebhook(request: WebhookRequest): Promise<VerifiedPaymentEvent> {
    const signature = request.headers["x-fake-paglog-signature"];
    if (!signature) throw new Error("Missing fake Paglog signature.");
    const expected = await hmacHex(this.webhookSecret, request.rawBody);
    if (!secureEqual(signature, expected)) throw new Error("Invalid fake Paglog signature.");

    const payload = JSON.parse(new TextDecoder().decode(request.rawBody)) as {
      id: string;
      type: VerifiedPaymentEvent["eventType"];
      occurredAt: string;
      chargeId: string;
      customerId?: string;
      amountCents?: string;
    };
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
