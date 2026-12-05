import {
  assertIdempotencyKey,
  assertPositiveCents,
  BankingError,
  BankingInvalidRequestError,
  type BankingUncertainReason,
} from "./banking-provider.ts";
import {
  C6BlockedError,
  type C6Client,
  type C6Outcome,
  C6RejectedError,
  C6ResponseError,
  type JsonObject,
  objectAt,
  textAt,
} from "./c6-client.ts";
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

// Cobrança do C6 (gateway alternativo, DESLIGADO). Fonte: YAML OpenAPI do portal do C6.
//
// - BOLETO: Boleto com liquidação via barra ou Pix (POST /v2/bank_slips, consulta e cancelamento
//   por external_reference_id). O id é definido por nós e "não pode ser reutilizado": o derivamos
//   da chave de idempotência, então repetir a mesma chave nunca emite duas cobranças.
// - PIX: cobrança imediata (PUT /v2/pix/cob/{txid}), txid derivado do mesmo jeito.
//
// Fora do que o YAML provou, o método lança C6BlockedError: split de cobrança, estorno (devolução
// de Pix move dinheiro), recebíveis, cancelamento de cobrança Pix e verifyWebhook. O webhook do C6
// não traz assinatura nem segredo: a baixa só vem da sincronização autenticada (getCharge).
// Pedido enviado sem resposta firme nunca é repetido; resolve-se por leitura com o mesmo id.

const BOLETO_PREFIX = "BOLETO:";
const PIX_PREFIX = "PIX:";
const BASE32 = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";
const REFERENCE_LENGTH = 26;
const MIN_PIX_EXPIRATION_SECONDS = 60;

/** Pedido enviado sem resposta firme: o efeito pode existir. Não repita; leia pelo mesmo id. */
export class C6OutcomeUnknownError extends BankingError {
  constructor(
    readonly operation: string,
    readonly reason: BankingUncertainReason,
  ) {
    super(`Resultado incerto em ${operation} (${reason}).`);
  }
}

export interface C6Payer {
  name: string;
  /** CPF ou CNPJ, só números. */
  taxId: string;
  email?: string;
  address: {
    address: string;
    neighborhood: string;
    city: string;
    state: string;
    zipCode: string;
  };
}

export interface C6ProviderDeps {
  client: C6Client;
  environment: "sandbox" | "production";
  /** Dados do pagador pelo cliente da EVA: o C6 não tem cadastro, o pagador vai em cada cobrança. */
  resolvePayer: (customerId: string) => Promise<C6Payer>;
  /** Chave Pix aleatória (EVP) cadastrada no C6; sem ela a cobrança PIX é recusada. */
  pixKey?: string;
  now?: () => number;
}

/** Id de 26 caracteres [A-Z2-7], estável para a mesma semente: serve de external_reference_id e txid. */
export async function c6Reference(seed: string): Promise<string> {
  const digest = new Uint8Array(
    await crypto.subtle.digest("SHA-256", new TextEncoder().encode(seed)),
  );
  let bits = 0;
  let value = 0;
  let out = "";
  for (const byte of digest) {
    value = (value << 8) | byte;
    bits += 8;
    while (bits >= 5 && out.length < REFERENCE_LENGTH) {
      out += BASE32[(value >>> (bits - 5)) & 31];
      bits -= 5;
    }
    value &= (1 << bits) - 1;
    if (out.length === REFERENCE_LENGTH) break;
  }
  return out;
}

/** Só o que o YAML mostra. WAITING_CONFIRMATION (pago, sem crédito na conta) segue pendente. */
const BANK_SLIP_STATUSES: Readonly<Record<string, ChargeStatus>> = {
  CREATED: "PENDING",
  WAITING_CONFIRMATION: "PENDING",
  PAID: "PAID",
  CANCELED: "CANCELLED",
};

const PIX_STATUSES: Readonly<Record<string, ChargeStatus>> = {
  ATIVA: "PENDING",
  CONCLUIDA: "PAID",
  REMOVIDA_PELO_USUARIO_RECEBEDOR: "CANCELLED",
  REMOVIDA_PELO_PSP: "CANCELLED",
};

const lookupIn = <T>(table: Readonly<Record<string, T>>, key: unknown): T | undefined =>
  typeof key === "string" && Object.hasOwn(table, key) ? table[key] : undefined;

const DATE_ONLY = /^\d{4}-\d{2}-\d{2}$/;

function statusOf(table: Readonly<Record<string, ChargeStatus>>, value: unknown): ChargeStatus {
  const status = lookupIn(table, value);
  if (!status) throw new C6ResponseError("Status de cobrança não documentado pelo C6.");
  return status;
}

function pick(source: JsonObject, fields: readonly string[]): JsonObject {
  const raw: JsonObject = {};
  for (const field of fields) if (source[field] !== undefined) raw[field] = source[field];
  return raw;
}

function boletoResult(body: JsonObject, fallbackDueDate?: string): ChargeResult {
  const reference = textAt(body.external_reference_id);
  const dueDate = textAt(body.due_date) ?? fallbackDueDate;
  if (!reference || !dueDate) throw new C6ResponseError("Cobrança do C6 sem id ou vencimento.");
  const method = objectAt(body.payment_method);
  const slip = objectAt(method?.bank_slip);
  const pix = objectAt(method?.pix);
  const barcode = textAt(slip?.bar_code);
  const copyPaste = textAt(pix?.qr_code);
  return {
    externalId: `${BOLETO_PREFIX}${reference}`,
    // A resposta de emissão não traz status: cobrança recém-emitida está CREATED.
    status: statusOf(BANK_SLIP_STATUSES, body.status ?? "CREATED"),
    amountCents: reaisToCents(body.amount),
    method: "BOLETO",
    dueDate,
    // O PDF exige token: não existe link público de pagamento no YAML.
    paymentUrl: "",
    ...(copyPaste ? { pixCopyPaste: copyPaste } : {}),
    ...(barcode ? { boletoBarcode: barcode } : {}),
    raw: {
      ...pick(body, ["id", "external_reference_id", "status", "amount", "due_date"]),
      ...(slip?.digitable_line !== undefined ? { digitable_line: slip.digitable_line } : {}),
    },
  };
}

function pixResult(body: JsonObject, fallbackDueDate?: string): ChargeResult {
  const txid = textAt(body.txid);
  const value = textAt(objectAt(body.valor)?.original);
  if (!txid || !value) throw new C6ResponseError("Cobrança Pix do C6 sem txid ou valor.");
  const calendar = objectAt(body.calendario);
  const created = textAt(calendar?.criacao);
  const lifetime = calendar?.expiracao;
  let dueDate = fallbackDueDate;
  if (!dueDate && created && typeof lifetime === "number") {
    const expires = new Date(Date.parse(created) + lifetime * 1000);
    if (!Number.isNaN(expires.getTime())) dueDate = expires.toISOString().slice(0, 10);
  }
  if (!dueDate) throw new C6ResponseError("Cobrança Pix do C6 sem prazo legível.");
  const location = textAt(body.location);
  const copyPaste = textAt(body.pixCopiaECola);
  return {
    externalId: `${PIX_PREFIX}${txid}`,
    // CobGerada (criação) não traz status; só a consulta (CobCompleta) traz.
    status: statusOf(PIX_STATUSES, body.status ?? "ATIVA"),
    amountCents: reaisToCents(value),
    method: "PIX",
    dueDate,
    paymentUrl: location ? `https://${location}` : "",
    ...(copyPaste ? { pixCopyPaste: copyPaste } : {}),
    raw: pick(body, ["txid", "status", "revisao", "location"]),
  };
}

function parseExternalId(externalId: string): { method: PaymentMethod; id: string } {
  if (externalId.startsWith(BOLETO_PREFIX)) {
    return { method: "BOLETO", id: externalId.slice(BOLETO_PREFIX.length) };
  }
  if (externalId.startsWith(PIX_PREFIX)) {
    return { method: "PIX", id: externalId.slice(PIX_PREFIX.length) };
  }
  throw new BankingInvalidRequestError("Id de cobrança do C6 fora do formato esperado.");
}

const slipPath = (id: string) => `/v2/bank_slips/${encodeURIComponent(id)}`;
const cobPath = (id: string) => `/v2/pix/cob/${encodeURIComponent(id)}`;

export class C6Provider implements PaymentProvider {
  readonly providerName = "c6";

  constructor(readonly deps?: C6ProviderDeps) {}

  private blocked(method: string, detail?: string): never {
    throw new C6BlockedError(`provider.${method}`, detail);
  }

  private connected(method: string): C6ProviderDeps {
    return this.deps ?? this.blocked(method);
  }

  /** O C6 não tem cadastro de pagador: o id da EVA vale como id externo e o pagador vai na cobrança. */
  async createCustomer(input: PaymentCustomerInput): Promise<ExternalCustomer> {
    this.connected("createCustomer");
    assertIdempotencyKey(input.idempotencyKey);
    return { externalId: input.internalCustomerId, status: "ACTIVE" };
  }

  async createRecipient(_input: RecipientInput): Promise<ExternalRecipient> {
    return this.blocked("createRecipient", "o C6 não tem cadastro de recebedor para split");
  }

  async createCharge(input: CreateChargeInput): Promise<ChargeResult> {
    const deps = this.connected("createCharge");
    assertIdempotencyKey(input.idempotencyKey);
    assertPositiveCents(input.amountCents);
    if (input.allocations.length > 0) {
      return this.blocked("createCharge", "split de cobrança sem documentação no C6");
    }
    if (!DATE_ONLY.test(input.dueDate)) {
      throw new BankingInvalidRequestError("Vencimento deve ser YYYY-MM-DD.");
    }
    const reference = await c6Reference(`${input.method}:${input.idempotencyKey}`);

    if (input.method === "BOLETO") {
      const payer = await deps.resolvePayer(input.externalCustomerId ?? input.customerId);
      const body: JsonObject = {
        external_reference_id: reference,
        amount: centsToReais(input.amountCents),
        due_date: input.dueDate,
        description: (input.description?.trim() || "Cobranca").slice(0, 100),
        payer: {
          name: payer.name.slice(0, 40),
          tax_id: payer.taxId,
          ...(payer.email ? { email: payer.email } : {}),
          address: {
            address: payer.address.address.slice(0, 40),
            neighborhood: payer.address.neighborhood.slice(0, 40),
            city: payer.address.city.slice(0, 40),
            state: payer.address.state,
            zip_code: payer.address.zipCode,
          },
        },
        // Carteira 15 em produção e 21 em sandbox, conforme o YAML.
        payment_method: {
          bank_slip: { billing_scheme: deps.environment === "production" ? "15" : "21" },
        },
      };
      const outcome = await deps.client.write("POST", "/v2/bank_slips", body);
      return await this.settleCreate(outcome, input, () => deps.client.probe(slipPath(reference)));
    }

    if (!deps.pixKey) {
      throw new BankingInvalidRequestError("Chave Pix do C6 não configurada.");
    }
    const now = (deps.now ?? Date.now)();
    const seconds = Math.floor((Date.parse(`${input.dueDate}T23:59:59-03:00`) - now) / 1000);
    if (!Number.isFinite(seconds) || seconds < MIN_PIX_EXPIRATION_SECONDS) {
      throw new BankingInvalidRequestError("Vencimento da cobrança Pix já passou.");
    }
    const outcome = await deps.client.write("PUT", cobPath(reference), {
      calendario: { expiracao: seconds },
      valor: { original: centsToReaisText(input.amountCents) },
      chave: deps.pixKey,
      ...(input.description?.trim()
        ? { solicitacaoPagador: input.description.trim().slice(0, 140) }
        : {}),
    });
    return await this.settleCreate(outcome, input, () => deps.client.probe(cobPath(reference)));
  }

  /**
   * Emissão: sucesso devolve a cobrança. Recusa ou incerteza lê o mesmo id: se a cobrança já existe
   * com o mesmo valor, a chamada anterior valeu e o resultado é o mesmo (idempotência).
   */
  private async settleCreate(
    outcome: C6Outcome,
    input: CreateChargeInput,
    lookup: () => Promise<C6Outcome>,
  ): Promise<ChargeResult> {
    const read = (body: JsonObject) =>
      input.method === "BOLETO"
        ? boletoResult(body, input.dueDate)
        : pixResult(body, input.dueDate);
    if (outcome.kind === "ok" && outcome.body) return read(outcome.body);
    if (outcome.kind === "ok") throw new C6ResponseError("Emissão do C6 sem corpo de resposta.");

    const found = await lookup().catch(() => undefined);
    if (found?.kind === "ok" && found.body) {
      const charge = read(found.body);
      if (charge.amountCents !== input.amountCents) {
        throw new C6ResponseError("Id de cobrança já usado no C6 com outro valor.");
      }
      return charge;
    }
    if (outcome.kind === "rejected") {
      throw new C6RejectedError(outcome.httpStatus, outcome.message);
    }
    throw new C6OutcomeUnknownError("createCharge", outcome.reason);
  }

  async getCharge(externalId: string): Promise<ChargeResult> {
    const { client } = this.connected("getCharge");
    const { method, id } = parseExternalId(externalId);
    return method === "BOLETO"
      ? boletoResult(await client.read(slipPath(id)))
      : pixResult(await client.read(cobPath(id)));
  }

  async cancelCharge(externalId: string, idempotencyKey: string): Promise<ChargeResult> {
    const { client } = this.connected("cancelCharge");
    assertIdempotencyKey(idempotencyKey);
    const { method, id } = parseExternalId(externalId);
    if (method === "PIX") {
      return this.blocked("cancelCharge", "remoção de cobrança Pix não confirmada no YAML lido");
    }
    const outcome = await client.write("PUT", `${slipPath(id)}/cancel`);
    if (outcome.kind === "rejected") throw new C6RejectedError(outcome.httpStatus, outcome.message);
    const charge = boletoResult(await client.read(slipPath(id)));
    if (outcome.kind === "uncertain" && charge.status !== "CANCELLED") {
      throw new C6OutcomeUnknownError("cancelCharge", outcome.reason);
    }
    return charge;
  }

  async refundCharge(_input: RefundInput): Promise<RefundResult> {
    return this.blocked("refundCharge", "devolução de Pix move dinheiro e não foi implementada");
  }

  async getSettlements(_input: {
    from: string;
    to: string;
    cursor?: string;
  }): Promise<{ items: Settlement[]; nextCursor?: string }> {
    return this.blocked("getSettlements", "recebíveis do C6 não foram mapeados");
  }

  /** O webhook do C6 não tem assinatura nem segredo: não prova origem, então nunca dá baixa. */
  async verifyWebhook(_request: WebhookRequest): Promise<VerifiedPaymentEvent> {
    return this.blocked(
      "verifyWebhook",
      "o webhook do C6 não é autenticado; a baixa vem da sincronização com leitura autenticada",
    );
  }
}
