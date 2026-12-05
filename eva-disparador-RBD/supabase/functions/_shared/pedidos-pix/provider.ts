import { AsaasClient, type AsaasEnvironment, type AsaasPayment } from "../gestor/asaas-client.ts";
import { paymentProviderFor } from "../payments/gateway-routing.ts";
import type {
  ChargeStatus,
  PaymentEventType,
  PaymentProvider,
} from "../payments/payment-provider.ts";

// Pix do consumidor do MobiPedidos: o que a edge precisa de um gateway, seja qual for.
// Asaas é completo. Paglog passa pelo contrato PaymentProvider: o adapter real lança
// PaglogBlockedError até chegarem a documentação e o sandbox; os testes usam o fake.
// Nenhuma função daqui guarda o CPF do consumidor: ele vai ao gateway e morre aqui.

export type PixGateway = "asaas" | "paglog";
export type PixChargeState =
  | "PENDING"
  | "PAID"
  | "REFUNDING"
  | "REFUNDED"
  | "CANCELLED"
  | "CHARGEBACK"
  | "OTHER";

/** Tipos que pedidos.mobipedidos_payment_event_apply aceita. */
export type PixEventType =
  | "PAYMENT_CONFIRMED"
  | "REFUND_CONFIRMED"
  | "REFUND_DENIED"
  | "CHARGEBACK"
  | "CHARGEBACK_REVERSED"
  | "CHARGE_CANCELLED"
  | "OBSERVE";

export interface PixWebhookEvent {
  eventId: string;
  type: PixEventType;
  providerChargeId: string;
}

export interface CreatePixInput {
  /** Id da cobrança no banco: repetir não cria outra no gateway. */
  idempotencyKey: string;
  externalReference: string;
  amountCents: bigint;
  dueDate: string;
  description: string;
  customer: { name: string; document: string };
  /** Referência da conta da loja na rota gravada. */
  accountRef: string;
}

export interface CreatedPix {
  providerChargeId: string;
  providerCustomerId: string | null;
  amountCents: bigint;
  copyPaste: string;
  qrImageBase64: string | null;
}

export interface ConsumerPixProvider {
  createPix(input: CreatePixInput): Promise<CreatedPix>;
  readCharge(providerChargeId: string): Promise<{ state: PixChargeState; amountCents: bigint }>;
  cancel(providerChargeId: string, idempotencyKey: string): Promise<void>;
  refund(input: {
    providerChargeId: string;
    amountCents: bigint;
    idempotencyKey: string;
  }): Promise<{ outcome: "completed" | "pending"; providerRefundId: string | null }>;
  /** null: corpo que não é evento de cobrança. Lança se a assinatura do provedor não confere. */
  parseWebhook(request: {
    headers: Record<string, string | undefined>;
    rawBody: Uint8Array;
  }): Promise<PixWebhookEvent | null>;
}

const ASAAS_EVENTS: Record<string, PixEventType> = {
  PAYMENT_RECEIVED: "PAYMENT_CONFIRMED",
  PAYMENT_CONFIRMED: "PAYMENT_CONFIRMED",
  PAYMENT_REFUNDED: "REFUND_CONFIRMED",
  PAYMENT_REFUND_DENIED: "REFUND_DENIED",
  PAYMENT_CHARGEBACK_REQUESTED: "CHARGEBACK",
  PAYMENT_CHARGEBACK_DISPUTE: "CHARGEBACK",
  PAYMENT_AWAITING_CHARGEBACK_REVERSAL: "CHARGEBACK_REVERSED",
  PAYMENT_DELETED: "CHARGE_CANCELLED",
};

export function asaasChargeState(
  payment: Pick<AsaasPayment, "status" | "deleted">,
): PixChargeState {
  if (payment.deleted) return "CANCELLED";
  switch (payment.status) {
    case "PENDING":
    case "OVERDUE":
      return "PENDING";
    case "RECEIVED":
    case "CONFIRMED":
      return "PAID";
    case "REFUND_REQUESTED":
    case "REFUND_IN_PROGRESS":
      return "REFUNDING";
    case "REFUNDED":
      return "REFUNDED";
    case "CHARGEBACK_REQUESTED":
    case "CHARGEBACK_DISPUTE":
      return "CHARGEBACK";
    default:
      return "OTHER";
  }
}

const isRecord = (value: unknown): value is Record<string, unknown> =>
  typeof value === "object" && value !== null && !Array.isArray(value);

export function parseAsaasPixWebhook(rawBody: Uint8Array): PixWebhookEvent | null {
  let body: unknown;
  try {
    body = JSON.parse(new TextDecoder().decode(rawBody));
  } catch {
    return null;
  }
  if (!isRecord(body) || !isRecord(body.payment)) return null;
  const { id, event } = body;
  const paymentId = body.payment.id;
  if (typeof id !== "string" || !id || typeof event !== "string" || typeof paymentId !== "string") {
    return null;
  }
  return { eventId: id, type: ASAAS_EVENTS[event] ?? "OBSERVE", providerChargeId: paymentId };
}

export function asaasPixProvider(
  apiKey: string,
  environment: "sandbox" | "production",
  fetcher: typeof fetch = fetch,
): ConsumerPixProvider {
  const client = new AsaasClient(
    { apiKey, environment: environment.toUpperCase() as AsaasEnvironment },
    fetcher,
  );
  return {
    async createPix(input) {
      const customer = await client.findOrCreateCustomer({
        name: input.customer.name,
        cpfCnpj: input.customer.document,
        externalReference: `mobipedidos-consumer:${input.idempotencyKey}`,
        ensureNotificationDisabled: true,
      });
      const payment = await client.createPayment({
        customer: customer.id,
        billingType: "PIX",
        valueCents: input.amountCents,
        dueDate: input.dueDate,
        description: input.description,
        externalReference: input.externalReference,
        idempotencyKey: input.idempotencyKey,
      });
      const qr = await client.getPixQrCode(payment.id);
      return {
        providerChargeId: payment.id,
        providerCustomerId: customer.id,
        amountCents: payment.valueCents,
        copyPaste: qr.payload,
        qrImageBase64: qr.encodedImage,
      };
    },
    async readCharge(id) {
      const payment = await client.getPayment(id);
      return { state: asaasChargeState(payment), amountCents: payment.valueCents };
    },
    cancel: (id) => client.cancelPayment(id),
    // O Asaas não aceita chave de idempotência no estorno. Quem evita o segundo POST é o worker,
    // que lê a cobrança antes e só estorna com o estado PAID.
    async refund({ providerChargeId, amountCents }) {
      const payment = await client.refundPayment(providerChargeId, amountCents, "Pedido cancelado");
      return {
        outcome: asaasChargeState(payment) === "REFUNDED" ? "completed" : "pending",
        providerRefundId: null,
      };
    },
    parseWebhook: ({ rawBody }) => Promise.resolve(parseAsaasPixWebhook(rawBody)),
  };
}

const CONTRACT_STATE: Record<ChargeStatus, PixChargeState> = {
  PENDING: "PENDING",
  PAID: "PAID",
  SETTLED: "PAID",
  CANCELLED: "CANCELLED",
  EXPIRED: "CANCELLED",
  REFUNDED: "REFUNDED",
  PARTIALLY_REFUNDED: "OTHER",
};

const CONTRACT_EVENT: Partial<Record<PaymentEventType, PixEventType>> = {
  PAYMENT_CONFIRMED: "PAYMENT_CONFIRMED",
  PAYMENT_SETTLED: "PAYMENT_CONFIRMED",
  REFUND_CONFIRMED: "REFUND_CONFIRMED",
  CHARGEBACK: "CHARGEBACK",
  CHARGE_CANCELLED: "CHARGE_CANCELLED",
  CHARGE_EXPIRED: "CHARGE_CANCELLED",
};

/** Qualquer provedor do contrato. Hoje: Paglog (bloqueada) e o fake dos testes. */
export function contractPixProvider(provider: PaymentProvider): ConsumerPixProvider {
  return {
    async createPix(input) {
      const customer = await provider.createCustomer({
        idempotencyKey: `${input.idempotencyKey}:customer`,
        internalCustomerId: input.idempotencyKey,
        name: input.customer.name,
        cpfToken: input.customer.document,
        metadata: { product: "MOBIPEDIDOS" },
      });
      const charge = await provider.createCharge({
        idempotencyKey: input.idempotencyKey,
        customerId: input.idempotencyKey,
        externalCustomerId: customer.externalId,
        amountCents: input.amountCents,
        method: "PIX",
        dueDate: input.dueDate,
        description: input.description,
        // Tudo para a conta da loja: a Yatta não entra na divisão.
        allocations: [{ recipientCode: input.accountRef, amountCents: input.amountCents }],
        metadata: { externalReference: input.externalReference },
      });
      if (!charge.pixCopyPaste) throw new Error("pix_payload_missing");
      return {
        providerChargeId: charge.externalId,
        providerCustomerId: customer.externalId,
        amountCents: charge.amountCents,
        copyPaste: charge.pixCopyPaste,
        qrImageBase64: null,
      };
    },
    async readCharge(id) {
      const charge = await provider.getCharge(id);
      return { state: CONTRACT_STATE[charge.status], amountCents: charge.amountCents };
    },
    async cancel(id, idempotencyKey) {
      await provider.cancelCharge(id, idempotencyKey);
    },
    async refund({ providerChargeId, amountCents, idempotencyKey }) {
      const refund = await provider.refundCharge({
        idempotencyKey,
        externalChargeId: providerChargeId,
        amountCents,
        reason: "Pedido cancelado",
      });
      if (refund.status === "FAILED") throw new Error("refund_failed");
      return {
        outcome: refund.status === "COMPLETED" ? "completed" : "pending",
        providerRefundId: refund.externalId,
      };
    },
    async parseWebhook(request) {
      const event = await provider.verifyWebhook(request);
      return {
        eventId: event.eventId,
        type: CONTRACT_EVENT[event.eventType] ?? "OBSERVE",
        providerChargeId: event.externalChargeId,
      };
    },
  };
}

export interface PixAccountSecret {
  gateway: PixGateway;
  environment: "sandbox" | "production";
  accountRef: string;
  apiKey: string;
}

export function parsePixAccountSecret(value: unknown): PixAccountSecret | null {
  if (!isRecord(value)) return null;
  const { gateway, environment, accountRef, apiKey } = value;
  if (
    (gateway !== "asaas" && gateway !== "paglog") ||
    (environment !== "sandbox" && environment !== "production") ||
    typeof accountRef !== "string" ||
    typeof apiKey !== "string" ||
    !apiKey
  )
    return null;
  return { gateway, environment, accountRef, apiKey };
}

export type PixProviderFactory = (secret: PixAccountSecret) => ConsumerPixProvider | null;

export const openPixProvider: PixProviderFactory = (secret) => {
  if (secret.gateway === "asaas") return asaasPixProvider(secret.apiKey, secret.environment);
  const provider = paymentProviderFor(secret.gateway);
  return provider ? contractPixProvider(provider) : null;
};
