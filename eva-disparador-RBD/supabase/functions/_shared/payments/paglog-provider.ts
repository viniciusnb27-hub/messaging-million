import { BankingInvalidRequestError, BankingUnavailableError } from "./banking-provider.ts";
import {
  type JsonObject,
  objectAt,
  type PaglogClient,
  paglogDescription,
  PaglogOutcomeUnknownError,
  paglogReference,
  PaglogRejectedError,
  PaglogResponseError,
  textAt,
} from "./paglog-client.ts";
import { centsToReais, centsToReaisText, reaisToCents } from "./paglog-money.ts";
import type {
  ChargeResult,
  ChargeStatus,
  CreateChargeInput,
  ExternalCustomer,
  ExternalRecipient,
  PaymentCustomerInput,
  PaymentMethod,
  PaymentProvider,
  RecipientInput,
  RefundInput,
  RefundResult,
  Settlement,
  VerifiedPaymentEvent,
  WebhookRequest,
} from "./payment-provider.ts";

export const PAGLOG_BLOCKED_MESSAGE =
  "bloqueado até a documentação oficial e o sandbox da Paglog (Jean)";

export class PaglogBlockedError extends Error {
  readonly retryable = false;
  constructor(
    readonly method: string,
    detail: string = PAGLOG_BLOCKED_MESSAGE,
  ) {
    super(`PaglogProvider.${method}: ${detail}.`);
    this.name = "PaglogBlockedError";
  }
}

export interface PaglogProviderDeps {
  client: PaglogClient;
  /** recipientCode da EVA para o `wallet_id` da Paglog. */
  resolveRecipientWallet: (recipientCode: string) => Promise<string>;
  /** Devolve o documento real de um `cpfToken`: o documento cru nunca passa pelo contrato. */
  resolveTaxId: (token: string) => Promise<string>;
}

/** `type_split` da doc: 0 = valor nominal, 1 = percentual. A EVA só divide em centavos. */
const SPLIT_NOMINAL = 0;

/** Só o que a doc mostra. CANCELED, EXPIRED e afins não têm grafia documentada. */
const CHARGE_STATUSES: Readonly<Record<string, ChargeStatus>> = {
  CREATED: "PENDING",
  PAID: "PAID",
};

const BILLING_METHODS: Readonly<Record<string, PaymentMethod>> = {
  PIX: "PIX",
  PIX_EXPRESS: "PIX",
  BOLETO: "BOLETO",
};

const lookupIn = <T>(table: Readonly<Record<string, T>>, key: unknown): T | undefined =>
  typeof key === "string" && Object.hasOwn(table, key) ? table[key] : undefined;

function chargeStatus(value: unknown): ChargeStatus {
  const status = lookupIn(CHARGE_STATUSES, value);
  if (!status) throw new PaglogResponseError("Status de cobrança não documentado pela Paglog.");
  return status;
}

function chargeMethod(value: unknown): PaymentMethod {
  const method = lookupIn(BILLING_METHODS, value);
  if (!method) throw new PaglogResponseError("Tipo de cobrança não documentado pela Paglog.");
  return method;
}

/** Só campos da cobrança: nome e documento do pagador nunca entram em `raw`. */
function chargeRaw(invoice: JsonObject): JsonObject {
  const raw: JsonObject = {};
  for (const field of [
    "invoice_id",
    "billing_type",
    "status",
    "duedate",
    "value",
    "external_reference",
  ]) {
    if (invoice[field] !== undefined) raw[field] = invoice[field];
  }
  return raw;
}

/** A doc usa `pix_details`, `details` ou o nível de cima, conforme o endpoint. */
function paymentDetails(invoice: JsonObject) {
  const details = objectAt(invoice.pix_details) ?? objectAt(invoice.details) ?? invoice;
  return {
    brcode: textAt(details.brcode),
    paymentUrl: textAt(details.link) ?? textAt(details.qrcode) ?? "",
  };
}

function toChargeResult(invoice: JsonObject, externalId: string): ChargeResult {
  // A consulta de exemplo da doc não traz valor nem vencimento: sem eles, não há o que presumir.
  if (invoice.value === undefined || !textAt(invoice.duedate)) {
    throw new PaglogResponseError("Cobrança da Paglog sem valor ou vencimento.");
  }
  const method = chargeMethod(invoice.billing_type);
  const { brcode, paymentUrl } = paymentDetails(invoice);
  return {
    externalId,
    status: chargeStatus(invoice.status),
    amountCents: reaisToCents(invoice.value),
    method,
    dueDate: invoice.duedate as string,
    paymentUrl,
    ...(brcode ? { [method === "PIX" ? "pixCopyPaste" : "boletoBarcode"]: brcode } : {}),
    raw: chargeRaw(invoice),
  };
}

function normalizedTaxId(value: string): string {
  const digits = value.replace(/\D/g, "");
  if (digits.length !== 11 && digits.length !== 14) {
    throw new BankingInvalidRequestError("Documento do pagador inválido para a Paglog.");
  }
  return digits;
}

const phoneField = (phone: string): JsonObject => {
  const digits = phone.replace(/\D/g, "");
  return digits.length === 11 ? { mobile_phone: digits } : { phone: digits };
};

/**
 * Adapter de cobrança da Paglog, feito só do que a coleção oficial documenta.
 *
 * Sem `deps` nada é chamado: é assim que o roteamento o instancia enquanto não há conexão.
 * Continuam bloqueados, por falta de API ou de doc: recebedor, estorno, liquidação e webhook.
 *
 * A API não tem idempotência nem busca por referência. Quem falha depois do envio recebe
 * PaglogOutcomeUnknownError e não deve repetir a cobrança: não há como achá-la sem o invoice_id.
 */
export class PaglogProvider implements PaymentProvider {
  readonly providerName = "paglog";

  constructor(private readonly deps?: PaglogProviderDeps) {}

  private blocked(method: string): never {
    throw new PaglogBlockedError(method);
  }

  private connected(method: string): PaglogProviderDeps {
    return this.deps ?? this.blocked(method);
  }

  /** O documento é a chave natural: consulta antes de criar, e repetir não duplica o pagador. */
  async createCustomer(input: PaymentCustomerInput): Promise<ExternalCustomer> {
    const { client, resolveTaxId } = this.connected("createCustomer");
    const taxId = normalizedTaxId(await resolveTaxId(input.cpfToken));

    const found = await client.probe(`/payer?payer_cpfcnpj=${encodeURIComponent(taxId)}`);
    if (found.kind === "ok") {
      const payerId = textAt(found.result.payer_id);
      if (!payerId) throw new PaglogResponseError("Consulta de pagador sem payer_id.");
      return { externalId: payerId, status: "ACTIVE" };
    }
    if (found.kind === "uncertain") {
      throw new BankingUnavailableError(`Consulta de pagador sem resposta (${found.reason}).`);
    }
    // A doc não mostra a resposta de pagador inexistente; só 400 e 404 seguem para o cadastro.
    if (found.httpStatus !== 400 && found.httpStatus !== 404) {
      throw new PaglogRejectedError(found.httpStatus, found.message);
    }

    const created = await client.write("/payer", {
      name: input.name,
      cpfcnpj: taxId,
      ...(input.email ? { email: input.email } : {}),
      ...(input.phone ? phoneField(input.phone) : {}),
    });
    if (created.kind === "rejected") {
      throw new PaglogRejectedError(created.httpStatus, created.message);
    }
    if (created.kind === "uncertain") {
      throw new PaglogOutcomeUnknownError("cadastro de pagador", created.reason);
    }
    const payerId = textAt(objectAt(created.result.payer)?.payer_id);
    if (!payerId) throw new PaglogOutcomeUnknownError("cadastro de pagador", "UNREADABLE_RESPONSE");
    return { externalId: payerId, status: "ACTIVE" };
  }

  /** POST /user pede e-mail, senha, endereço e nascimento, que RecipientInput não traz. */
  async createRecipient(_input: RecipientInput): Promise<ExternalRecipient> {
    throw new PaglogBlockedError(
      "createRecipient",
      "POST /user pede dados que RecipientInput não traz, e a conta nasce inativa",
    );
  }

  async createCharge(input: CreateChargeInput): Promise<ChargeResult> {
    const { client, resolveRecipientWallet } = this.connected("createCharge");
    const allocated = input.allocations.reduce((sum, item) => sum + item.amountCents, 0n);
    if (input.amountCents <= 0n || allocated !== input.amountCents) {
      throw new BankingInvalidRequestError("Split da cobrança não fecha com o valor.");
    }
    if (!input.externalCustomerId) {
      throw new BankingInvalidRequestError("Cobrança da Paglog precisa do payer_id.");
    }

    const reference = await paglogReference(input.idempotencyKey);
    const split = await Promise.all(
      input.allocations.map(async (item) => {
        const walletId = await resolveRecipientWallet(item.recipientCode);
        if (!walletId) throw new BankingInvalidRequestError("Recebedor sem carteira na Paglog.");
        return { wallet_id: walletId, value: centsToReaisText(item.amountCents) };
      }),
    );
    const common = {
      payer_id: input.externalCustomerId,
      value: centsToReais(input.amountCents),
      duedate: input.dueDate,
      // Boleto sem estes campos cobra 2% de multa e 1% de juros por padrão da Paglog.
      fine_value: 0,
      interest_value: 0,
      type_split: SPLIT_NOMINAL,
      split_invoice: split,
    };
    const outcome =
      input.method === "PIX"
        ? await client.write("/invoice/pix", {
            ...common,
            description: paglogDescription(reference, input.description),
            external_reference: reference,
          })
        : await client.write("/transfer/boleto", {
            ...common,
            descriptions: [{ text: paglogDescription(reference, input.description) }],
          });

    if (outcome.kind === "rejected") {
      throw new PaglogRejectedError(outcome.httpStatus, outcome.message);
    }
    if (outcome.kind === "uncertain") {
      throw new PaglogOutcomeUnknownError("criação de cobrança", outcome.reason);
    }
    const invoice = objectAt(outcome.result.invoice);
    const externalId = textAt(invoice?.invoice_id);
    if (!invoice || !externalId) {
      throw new PaglogOutcomeUnknownError("criação de cobrança", "UNREADABLE_RESPONSE");
    }
    // Daqui em diante a cobrança existe: resposta estranha é incerteza, nunca falha de criação.
    let charge: ChargeResult;
    try {
      charge = toChargeResult({ duedate: input.dueDate, ...invoice }, externalId);
    } catch {
      throw new PaglogOutcomeUnknownError("criação de cobrança", "UNREADABLE_RESPONSE");
    }
    if (charge.amountCents !== input.amountCents) {
      throw new PaglogOutcomeUnknownError("criação de cobrança", "UNREADABLE_RESPONSE");
    }
    return charge;
  }

  async getCharge(externalId: string): Promise<ChargeResult> {
    const { client } = this.connected("getCharge");
    const invoice = await client.read(`/invoice?invoice_id=${encodeURIComponent(externalId)}`);
    return toChargeResult(invoice, externalId);
  }

  /** Lê antes para falhar sem efeito: depois do cancelamento a doc só devolve uma mensagem. */
  async cancelCharge(externalId: string, _idempotencyKey: string): Promise<ChargeResult> {
    const { client } = this.connected("cancelCharge");
    const invoice = await client.read(`/invoice?invoice_id=${encodeURIComponent(externalId)}`);
    if (invoice.billing_type === "PIX_EXPRESS") {
      throw new PaglogBlockedError(
        "cancelCharge",
        "Pix Express só é cancelado como informação e continua pagável até expirar",
      );
    }
    const charge = toChargeResult(invoice, externalId);
    if (charge.status !== "PENDING") {
      throw new PaglogResponseError("Só cobrança ainda não paga pode ser cancelada na Paglog.");
    }

    const outcome = await client.write("/invoice/update-invoice", { invoice_id: externalId });
    if (outcome.kind === "rejected") {
      throw new PaglogRejectedError(outcome.httpStatus, outcome.message);
    }
    if (outcome.kind === "uncertain") {
      throw new PaglogOutcomeUnknownError("cancelamento de cobrança", outcome.reason);
    }
    return { ...charge, status: "CANCELLED" };
  }

  async refundCharge(_input: RefundInput): Promise<RefundResult> {
    return this.blocked("refundCharge");
  }

  /** Recebíveis não trazem o invoice_id: não dá para ligar a liquidação à cobrança. */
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
