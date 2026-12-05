// Roteamento de cobrança por parceiro (frente 4).
//
// Cada organização escolhe ASAAS ou PAGLOG (docs/28_FLOW_CELOMAR_CONTRATOS.md).
// Este módulo resolve o gateway efetivo e concentra a emissão de cobranças
// no Asaas usada pelo portal público e pelo outbox-worker. Nenhuma chave de API
// sai daqui: credenciais não entram em log, erro, resposta nem provider_payload.

import {
  AsaasClient,
  type AsaasCredentials,
  type AsaasEnvironment,
  type AsaasPayment,
} from "./asaas-client.ts";
import { decryptJson, encryptJson } from "./crypto.ts";
import { revealPersonCpf } from "./person-cpf.ts";

export type PaymentGateway = "ASAAS" | "PAGLOG";
export type PaymentMethod = "PIX" | "BOLETO";
export type ReceivableSource = "LEGACY_ASSET" | "UNIVERSAL";

export interface ResolvedPaymentGateway {
  gateway: PaymentGateway;
  asaas?: AsaasCredentials;
  // Origem da credencial, para diagnóstico. Nunca o valor.
  credentialSource?: "VAULT" | "ENVIRONMENT";
}

// Interface mínima do cliente Supabase usada aqui. Mantida solta para aceitar o
// SupabaseClient real sem importar esm.sh (os testes rodam sem rede).
// deno-lint-ignore no-explicit-any
type AnyFunction = (...args: any[]) => any;
export interface ServiceClientLike {
  rpc: AnyFunction;
  from: AnyFunction;
  schema?: AnyFunction;
}

export type EnvReader = (name: string) => string | undefined;

const denoEnv: EnvReader = (name) => Deno.env.get(name);

interface RpcError {
  code?: string;
  message?: string;
}

interface RpcResult {
  data: unknown;
  error: RpcError | null;
}

// Erro de negócio da emissão no Asaas: mensagem segura para o cliente final e
// sem retry automático.
export class AsaasRoutingError extends Error {
  readonly retryable = false;
  constructor(message: string) {
    super(message);
    this.name = "AsaasRoutingError";
  }
}

function routineIsMissing(error: RpcError): boolean {
  // PGRST202: função não encontrada no cache do PostgREST.
  // PGRST106: schema não exposto pela API. 42883: função inexistente.
  return (
    error.code === "PGRST202" ||
    error.code === "PGRST106" ||
    error.code === "42883" ||
    /could not find the function|schema must be one of/i.test(String(error.message ?? ""))
  );
}

// Chama uma função do schema `app`. Se o schema não estiver exposto pela API,
// tenta o mesmo nome em `public` (wrapper). Devolve `missing` quando nenhuma
// das duas existe, para o chamador decidir o padrão de compatibilidade.
async function callAppFunction(
  client: ServiceClientLike,
  name: string,
  args: Record<string, unknown>,
): Promise<{ data: unknown; missing: boolean }> {
  const attempts: Array<() => PromiseLike<RpcResult>> = [];
  if (typeof client.schema === "function") {
    attempts.push(() => client.schema!("app").rpc(name, args));
  }
  attempts.push(() => client.rpc(name, args));

  for (const attempt of attempts) {
    const result = await attempt();
    if (!result.error) return { data: result.data, missing: false };
    if (!routineIsMissing(result.error)) {
      throw new Error(`Falha ao consultar ${name} (${result.error.code ?? "erro"}).`);
    }
  }
  return { data: null, missing: true };
}

function asRecord(value: unknown): Record<string, unknown> | null {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : null;
}

export function normalizeGateway(value: unknown): PaymentGateway {
  return String(value ?? "").toUpperCase() === "ASAAS" ? "ASAAS" : "PAGLOG";
}

export function normalizeAsaasEnvironment(value: unknown): AsaasEnvironment {
  return String(value ?? "").toUpperCase() === "PRODUCTION" ? "PRODUCTION" : "SANDBOX";
}

export async function resolvePaymentGateway(
  serviceClient: ServiceClientLike,
  organizationId: string,
  options: { env?: EnvReader } = {},
): Promise<ResolvedPaymentGateway> {
  const env = options.env ?? denoEnv;
  const args = { target_organization_id: organizationId };

  const settings = await callAppFunction(serviceClient, "payment_gateway_for", args);
  const settingsRecord = asRecord(settings.data);
  // Sem configuração gravada, mantém PAGLOG por compatibilidade (contrato §1).
  const gateway = normalizeGateway(settingsRecord?.gateway);
  if (gateway === "PAGLOG") return { gateway };

  const credentials = await callAppFunction(serviceClient, "asaas_credentials_for", args);
  const credentialRecord = asRecord(credentials.data);
  const vaultKey = typeof credentialRecord?.apiKey === "string" ? credentialRecord.apiKey : "";
  if (vaultKey) {
    const webhookToken =
      typeof credentialRecord?.webhookToken === "string" && credentialRecord.webhookToken
        ? credentialRecord.webhookToken
        : undefined;
    return {
      gateway,
      credentialSource: "VAULT",
      asaas: {
        apiKey: vaultKey,
        environment: normalizeAsaasEnvironment(
          credentialRecord?.environment ?? settingsRecord?.asaasEnvironment,
        ),
        ...(webhookToken ? { webhookToken } : {}),
      },
    };
  }

  const envKey = env("ASAAS_API_KEY") ?? "";
  if (envKey) {
    const webhookToken = env("ASAAS_WEBHOOK_TOKEN") || undefined;
    return {
      gateway,
      credentialSource: "ENVIRONMENT",
      asaas: {
        apiKey: envKey,
        environment: normalizeAsaasEnvironment(env("ASAAS_ENVIRONMENT")),
        ...(webhookToken ? { webhookToken } : {}),
      },
    };
  }

  return { gateway };
}

// Métodos públicos do AsaasClient usados aqui. Os testes injetam um cliente
// fake com a mesma forma; em produção é sempre o AsaasClient real.
export type AsaasClientContract = Pick<
  AsaasClient,
  | "findOrCreateCustomer"
  | "createPayment"
  | "getPayment"
  | "getPixQrCode"
  | "getBoletoIdentificationField"
  | "cancelPayment"
> & {
  // Ambiente da conta (o AsaasClient real sempre tem). Chave do cliente Asaas
  // gravado por pessoa (person_gateway_customers); sem ele, nada é gravado.
  readonly environment?: AsaasEnvironment;
};

export type AsaasClientFactory = (
  credentials: AsaasCredentials,
) => AsaasClientContract | Promise<AsaasClientContract>;

// Import estático de `./asaas-client.ts`: o bundle das Edge Functions inclui o
// cliente junto com este módulo.
export const loadAsaasClient: AsaasClientFactory = (credentials) => new AsaasClient(credentials);

export function asaasPaymentExternalReference(
  organizationId: string,
  receivableId: string,
): string {
  return `flow:${organizationId}:${receivableId}`;
}

export function asaasCustomerExternalReference(
  organizationId: string,
  counterpartyId: string,
): string {
  return `flow-customer:${organizationId}:${counterpartyId}`;
}

// Cliente Asaas da pessoa titular da família (planos da Luto), que não tem
// cadastro em counterparties.
export function asaasPersonCustomerExternalReference(
  organizationId: string,
  personId: string,
): string {
  return `flow-person:${organizationId}:${personId}`;
}

// Abertas e reaproveitáveis.
export const ASAAS_OPEN_STATUSES = ["PENDING", "OVERDUE", "AWAITING_RISK_ANALYSIS"];
// Abertas, sem pagamento e que podem ser canceladas para reemissão.
export const ASAAS_CANCELABLE_STATUSES = ["PENDING", "OVERDUE"];
export const ASAAS_PAID_STATUSES = [
  "RECEIVED",
  "CONFIRMED",
  "RECEIVED_IN_CASH",
  "DUNNING_RECEIVED",
];

export interface LocalCharge {
  id: string;
  organizationId: string;
  provider: string;
  externalId: string | null;
  externalCustomerId: string | null;
  method: PaymentMethod;
  status: string;
  amountCents: bigint;
  dueDate: string;
  providerPayload: Record<string, unknown>;
}

export interface ChargeLateTerms {
  lateFeeBasisPoints: number;
  lateInterestMonthlyBasisPoints: number;
}

export interface ReceivableContext {
  counterpartyId: string | null;
  terms: ChargeLateTerms;
  description: string;
  // Família (households) do acordo universal sem counterparty e a pessoa
  // titular dela (households.primary_person_id), quem paga no Asaas.
  householdId?: string | null;
  payerPersonId?: string | null;
}

export interface BillingCustomer {
  counterpartyId: string;
  name: string;
  cpfCnpj: string;
  email?: string;
  mobilePhone?: string;
}

// Pessoa titular como cliente de cobrança. O CPF vem de
// reveal_person_cpf_ciphertext (finalidade ASAAS_CUSTOMER); nome e e-mail do
// cadastro (people e person_contacts).
export interface PayerBillingCustomer {
  personId: string;
  name: string;
  cpfCnpj: string;
  email?: string;
}

export interface AsaasChargeDetails {
  // Link principal (compatibilidade): boleto em PDF no boleto, fatura no Pix.
  paymentUrl?: string;
  invoiceUrl?: string;
  bankSlipUrl?: string;
  pixCopyPaste?: string;
  pixQrCodeImage?: string;
  pixExpiresAt?: string;
  boletoDigitableLine?: string;
  boletoBarCode?: string;
}

export interface SaveAsaasChargeInput extends AsaasChargeDetails {
  externalId: string;
  externalCustomerId: string;
  asaasStatus: string;
  dueDate: string;
  externalReference: string;
  billingType: PaymentMethod;
}

// Acesso a dados da emissão. Implementação real em `supabaseAsaasChargeStore`;
// os testes usam uma versão em memória.
export interface AsaasChargeStore {
  getCharge(chargeId: string): Promise<LocalCharge>;
  // Cobranças abertas da parcela em qualquer forma de pagamento.
  listOpenCharges(input: ReceivableRef): Promise<LocalCharge[]>;
  getReceivableContext(input: ReceivableRef): Promise<ReceivableContext>;
  getBillingCustomer(organizationId: string, counterpartyId: string): Promise<BillingCustomer>;
  saveAsaasCharge(chargeId: string, input: SaveAsaasChargeInput): Promise<void>;
  cancelCharge(chargeId: string): Promise<void>;
  // Família sem counterparty (frente H19). Opcionais: um store sem eles só
  // emite para counterparty, como antes.
  getPayerBillingCustomer?(organizationId: string, personId: string): Promise<PayerBillingCustomer>;
  // Cliente Asaas já gravado para a pessoa, por empresa e ambiente (ou null).
  findPayerAsaasCustomer?(
    organizationId: string,
    personId: string,
    environment: AsaasEnvironment,
  ): Promise<string | null>;
  savePayerAsaasCustomer?(
    organizationId: string,
    personId: string,
    environment: AsaasEnvironment,
    customerId: string,
  ): Promise<void>;
  // Id gravado que o Asaas não reconhece mais: vira STALE (nada é apagado).
  markPayerAsaasCustomerStale?(
    organizationId: string,
    personId: string,
    environment: AsaasEnvironment,
    customerId: string,
  ): Promise<void>;
}

export interface ReceivableRef {
  organizationId: string;
  receivableSource: ReceivableSource;
  receivableId: string;
}

export interface AsaasRoutingDeps {
  store: AsaasChargeStore;
  asaas: AsaasClientContract;
  // Ponto de extensão da divisão do pagamento (split). Padrão: chargeSplitRules,
  // que não divide nada.
  splitRules?: (input: ReceivableRef) => readonly AsaasSplitRule[];
}

// Divisão do pagamento (split) no Asaas. Desligada por decisão do dono (chave
// billing.split e planRules.pricing.telemedicine.partnerBilling.automaticSplit
// = false): a EVA fatura a Luto à parte, sem divisão automática. Para ligar no
// futuro: devolver as regras aqui (ou em deps.splitRules), mandar o campo
// `split` no createPayment do asaas-client.ts e conferir a chave billing.split.
export interface AsaasSplitRule {
  walletId: string;
  fixedValueCents?: bigint;
  percentualBasisPoints?: number;
}

export function chargeSplitRules(_input: ReceivableRef): readonly AsaasSplitRule[] {
  return [];
}

export interface EmitAsaasChargeInput extends ReceivableRef {
  chargeId: string;
  method: PaymentMethod;
  amountCents: bigint;
  // Vencimento no Asaas; sem valor, usa o vencimento da cobrança local.
  dueDate?: string;
  idempotencyKey: string;
  // Multa já embutida no valor atualizado (parcela vencida): não repetir no Asaas.
  lateFeeAlreadyApplied: boolean;
  counterpartyId?: string | null;
  // Pessoa titular que paga (família sem counterparty). Sem valor, vem do contexto.
  payerPersonId?: string | null;
  description?: string;
}

export interface AsaasChargeResult extends AsaasChargeDetails {
  chargeId: string;
  externalId: string;
  status: "PENDING";
  amountCents: string;
  dueDate: string;
  reused: boolean;
}

function paymentUrlFor(payment: AsaasPayment, method: PaymentMethod): string | undefined {
  const url =
    method === "BOLETO" ? (payment.bankSlipUrl ?? payment.invoiceUrl) : payment.invoiceUrl;
  return url || undefined;
}

async function fetchChargeDetails(
  asaas: AsaasClientContract,
  payment: AsaasPayment,
  method: PaymentMethod,
): Promise<AsaasChargeDetails> {
  const details: AsaasChargeDetails = {
    paymentUrl: paymentUrlFor(payment, method),
    invoiceUrl: payment.invoiceUrl || undefined,
    bankSlipUrl: method === "BOLETO" ? payment.bankSlipUrl || undefined : undefined,
  };
  if (method === "BOLETO") {
    const boleto = await asaas.getBoletoIdentificationField(payment.id);
    details.boletoDigitableLine = boleto.identificationField || undefined;
    details.boletoBarCode = boleto.barCode || undefined;
  }
  try {
    const pix = await asaas.getPixQrCode(payment.id);
    details.pixCopyPaste = pix.payload || undefined;
    details.pixQrCodeImage = pix.encodedImage || undefined;
    details.pixExpiresAt = pix.expirationDate || undefined;
  } catch (error) {
    // Boleto pode não ter Pix híbrido (conta sem chave Pix): segue só com a linha.
    if (method === "PIX") throw error;
  }
  if (method === "PIX" && !details.pixCopyPaste) {
    throw new Error("Asaas não devolveu o Pix copia e cola.");
  }
  if (method === "BOLETO" && !details.boletoDigitableLine) {
    throw new Error("Asaas não devolveu a linha digitável do boleto.");
  }
  return details;
}

function ensureNotPaid(payment: AsaasPayment): void {
  if (ASAAS_PAID_STATUSES.includes(String(payment.status))) {
    throw new AsaasRoutingError("Já existe um pagamento identificado para esta parcela.");
  }
}

export function isAsaasPaymentOpen(payment: AsaasPayment): boolean {
  return !payment.deleted && ASAAS_OPEN_STATUSES.includes(String(payment.status));
}

export function asaasErrorCode(error: unknown): string | undefined {
  if (error && typeof error === "object" && "code" in error) {
    const code = (error as { code?: unknown }).code;
    return typeof code === "string" ? code : undefined;
  }
  return undefined;
}

// Falha que vale tentar de novo pelo outbox? Erros de negócio e erros do Asaas
// marcados como não repetíveis (credencial, requisição recusada, conflito) não.
export function isRetryableAsaasFailure(error: unknown): boolean {
  if (error instanceof AsaasRoutingError) return false;
  if (error && typeof error === "object" && "retryable" in error) {
    return (error as { retryable?: unknown }).retryable !== false;
  }
  return true;
}

// Cancela no Asaas a cobrança aberta e sem pagamento (PENDING/OVERDUE).
// Paga: erro, nada é cancelado. Em análise: erro, tentar mais tarde. Já
// excluída ou encerrada sem pagamento: nada a fazer no Asaas. Devolve se
// chamou o cancelamento no Asaas.
async function cancelUnpaidAsaasPayment(
  asaas: AsaasClientContract,
  payment: AsaasPayment,
): Promise<boolean> {
  ensureNotPaid(payment);
  if (!payment.deleted && ASAAS_CANCELABLE_STATUSES.includes(String(payment.status))) {
    await asaas.cancelPayment(payment.id);
    return true;
  }
  if (isAsaasPaymentOpen(payment)) {
    throw new AsaasRoutingError(
      "A cobrança anterior desta parcela está em análise no Asaas. Tente mais tarde.",
    );
  }
  return false;
}

// Status locais de cobrança ainda viva (mesmo critério de listOpenCharges, mais
// EXPIRED: o Asaas mantém a cobrança vencida aberta).
export const LOCAL_OPEN_CHARGE_STATUSES = ["CREATED", "REGISTERED", "PENDING", "EXPIRED"];

// Evento do outbox (destino ASAAS) que pede o cancelamento de uma cobrança cuja
// parcela foi cancelada no Flow. Enfileirado pela migration 202610170022 quando
// uma parcela de caução da locação já emitida é cancelada no acerto final.
export const ASAAS_CHARGE_CANCELLATION_EVENT = "CHARGE_CANCELLATION_REQUESTED";

export type AsaasChargeCancellationOutcome =
  // cobrança cancelada no Asaas e localmente
  | "CANCELLED_IN_GATEWAY"
  // já excluída ou encerrada sem pagamento no Asaas; só a cobrança local muda
  | "ALREADY_CLOSED_IN_GATEWAY"
  // nunca chegou ao gateway; só a cobrança local muda
  | "CANCELLED_LOCALLY"
  // cobrança local já não estava aberta; nada muda
  | "NOT_OPEN";

// Cancela uma cobrança local e, se ela foi emitida no Asaas, a cobrança no
// Asaas, com as mesmas regras da reemissão (retireStaleAsaasCharges): paga ou
// em análise no Asaas vira erro de negócio e nada é cancelado. `asaas` pode ser
// nulo quando a organização não tem credencial; só é exigido se a cobrança
// tiver id no Asaas.
export async function cancelAsaasCharge(
  deps: { store: AsaasChargeStore; asaas: AsaasClientContract | null },
  input: { organizationId: string; chargeId: string },
): Promise<AsaasChargeCancellationOutcome> {
  const charge = await deps.store.getCharge(input.chargeId);
  if (charge.organizationId !== input.organizationId) {
    throw new AsaasRoutingError("Cobrança de outra organização.");
  }
  if (!LOCAL_OPEN_CHARGE_STATUSES.includes(charge.status)) return "NOT_OPEN";
  if (!charge.externalId) {
    await deps.store.cancelCharge(charge.id);
    return "CANCELLED_LOCALLY";
  }
  if (charge.provider !== "ASAAS") {
    throw new AsaasRoutingError("Cobrança emitida em outro gateway; cancele no gateway de origem.");
  }
  if (!deps.asaas) {
    throw new AsaasRoutingError("Credenciais do Asaas indisponíveis para cancelar a cobrança.");
  }
  let payment: AsaasPayment | null;
  try {
    payment = await deps.asaas.getPayment(charge.externalId);
  } catch (error) {
    if (asaasErrorCode(error) !== "asaas_not_found") throw error;
    payment = null;
  }
  const cancelledInGateway = payment ? await cancelUnpaidAsaasPayment(deps.asaas, payment) : false;
  await deps.store.cancelCharge(charge.id);
  return cancelledInGateway ? "CANCELLED_IN_GATEWAY" : "ALREADY_CLOSED_IN_GATEWAY";
}

// Antes de criar a cobrança local. A externalReference é única por parcela, então
// o Asaas só pode ter uma cobrança viva por parcela:
// - cobrança Asaas da mesma forma e mesmo valor: mantida para reaproveitar;
// - cobrança Asaas com outro valor ou outra forma: cancelada no Asaas e
//   localmente, só se ainda estiver aberta e sem pagamento (PENDING/OVERDUE);
//   paga ou em análise: erro claro, nada é cancelado;
// - cobrança local nunca enviada, mesma forma e outro valor: cancelada;
// - cobrança aberta em outro gateway, mesma forma e outro valor: erro.
export async function retireStaleAsaasCharges(
  deps: AsaasRoutingDeps,
  input: ReceivableRef & { method: PaymentMethod; amountCents: bigint },
): Promise<string[]> {
  const cancelled: string[] = [];
  const open = await deps.store.listOpenCharges(input);
  for (const charge of open) {
    const sameMethod = charge.method === input.method;
    const sameAmount = charge.amountCents === input.amountCents;
    if (charge.provider === "ASAAS" && charge.externalId) {
      if (sameMethod && sameAmount) continue;
      const payment = await deps.asaas.getPayment(charge.externalId);
      await cancelUnpaidAsaasPayment(deps.asaas, payment);
      await deps.store.cancelCharge(charge.id);
      cancelled.push(charge.id);
      continue;
    }
    if (!sameMethod || sameAmount) continue;
    if (!charge.externalId) {
      // Nunca chegou a nenhum gateway.
      await deps.store.cancelCharge(charge.id);
      cancelled.push(charge.id);
      continue;
    }
    throw new AsaasRoutingError(
      "Existe uma cobrança aberta em outro gateway para esta parcela. Procure o atendimento.",
    );
  }
  return cancelled;
}

interface ResolvedAsaasCustomer {
  id: string;
  // Veio de person_gateway_customers (sem consultar o Asaas).
  cached: boolean;
  markStale?: () => Promise<void>;
}

// Erro do Asaas para cliente inexistente/removido (400 invalid_customer ou 404).
export function isUnknownAsaasCustomerError(error: unknown): boolean {
  const code = asaasErrorCode(error);
  if (code === "asaas_not_found") return true;
  if (code !== "asaas_request_rejected") return false;
  const providerErrors = (error as { providerErrors?: unknown }).providerErrors;
  return (
    Array.isArray(providerErrors) &&
    providerErrors.some((item) =>
      /customer/i.test(String((item as { code?: unknown })?.code ?? "")),
    )
  );
}

// Cliente Asaas da cobrança: o counterparty (veículos, como antes) ou, sem
// ele, a pessoa titular da família. O cliente da pessoa é gravado por pessoa,
// empresa e ambiente; com ele gravado o CPF nem é lido de novo.
async function resolveAsaasCustomer(
  deps: AsaasRoutingDeps,
  input: EmitAsaasChargeInput,
  context: ReceivableContext,
  refresh: boolean,
): Promise<ResolvedAsaasCustomer> {
  const counterpartyId = input.counterpartyId || context.counterpartyId;
  if (counterpartyId) {
    const customer = await deps.store.getBillingCustomer(input.organizationId, counterpartyId);
    const created = await deps.asaas.findOrCreateCustomer({
      name: customer.name,
      cpfCnpj: customer.cpfCnpj,
      ...(customer.email ? { email: customer.email } : {}),
      ...(customer.mobilePhone ? { mobilePhone: customer.mobilePhone } : {}),
      externalReference: asaasCustomerExternalReference(input.organizationId, counterpartyId),
    });
    return { id: created.id, cached: false };
  }

  const personId = input.payerPersonId || context.payerPersonId;
  const store = deps.store;
  if (!personId || typeof store.getPayerBillingCustomer !== "function") {
    throw new AsaasRoutingError("Cadastro do cliente incompleto para emitir a cobrança.");
  }
  const environment = deps.asaas.environment;
  if (!refresh && environment && store.findPayerAsaasCustomer) {
    const saved = await store.findPayerAsaasCustomer(input.organizationId, personId, environment);
    if (saved) {
      return {
        id: saved,
        cached: true,
        markStale: store.markPayerAsaasCustomerStale
          ? () =>
              store.markPayerAsaasCustomerStale!(input.organizationId, personId, environment, saved)
          : undefined,
      };
    }
  }
  const payer = await store.getPayerBillingCustomer(input.organizationId, personId);
  const created = await deps.asaas.findOrCreateCustomer({
    name: payer.name,
    cpfCnpj: payer.cpfCnpj,
    ...(payer.email ? { email: payer.email } : {}),
    externalReference: asaasPersonCustomerExternalReference(input.organizationId, personId),
    // As mensagens da família saem pela EVA, nunca pelo Asaas.
    ensureNotificationDisabled: true,
  });
  if (environment && store.savePayerAsaasCustomer) {
    await store.savePayerAsaasCustomer(input.organizationId, personId, environment, created.id);
  }
  return { id: created.id, cached: false };
}

// Emite (ou reaproveita) no Asaas a cobrança local já criada pelo comando SQL.
export async function emitAsaasCharge(
  deps: AsaasRoutingDeps,
  input: EmitAsaasChargeInput,
): Promise<AsaasChargeResult> {
  const charge = await deps.store.getCharge(input.chargeId);
  if (charge.amountCents !== input.amountCents) {
    throw new Error("A cobrança local divergiu do valor atualizado.");
  }

  let idempotencySuffix = "";
  if (charge.provider === "ASAAS" && charge.externalId) {
    const existing = await deps.asaas.getPayment(charge.externalId);
    ensureNotPaid(existing);
    if (isAsaasPaymentOpen(existing) && existing.valueCents === charge.amountCents) {
      const details = await fetchChargeDetails(deps.asaas, existing, input.method);
      const dueDate = existing.dueDate || charge.dueDate;
      await deps.store.saveAsaasCharge(charge.id, {
        ...details,
        externalId: existing.id,
        externalCustomerId: charge.externalCustomerId ?? String(existing.customer ?? ""),
        asaasStatus: String(existing.status),
        dueDate,
        externalReference: asaasPaymentExternalReference(input.organizationId, input.receivableId),
        billingType: input.method,
      });
      return {
        ...details,
        chargeId: charge.id,
        externalId: existing.id,
        status: "PENDING",
        amountCents: charge.amountCents.toString(),
        dueDate,
        reused: true,
      };
    }
    // Cancelada ou removida no Asaas: emite substituta com outra chave.
    idempotencySuffix = `:replaces:${charge.externalId}`;
  }

  const context = await deps.store.getReceivableContext(input);
  if ((deps.splitRules ?? chargeSplitRules)(input).length > 0) {
    // Ponto de extensão: o cliente Asaas ainda não manda o campo split.
    throw new AsaasRoutingError("A divisão do pagamento ainda não está disponível.");
  }
  let asaasCustomer = await resolveAsaasCustomer(deps, input, context, false);

  const externalReference = asaasPaymentExternalReference(input.organizationId, input.receivableId);
  const fine = input.lateFeeAlreadyApplied ? 0 : context.terms.lateFeeBasisPoints;
  const interest = context.terms.lateInterestMonthlyBasisPoints;
  const requestedDueDate = input.dueDate || charge.dueDate;
  const createFor = (customerId: string) =>
    // O cliente da frente 1 devolve a cobrança viva com a mesma externalReference,
    // se houver, em vez de criar outra.
    deps.asaas.createPayment({
      customer: customerId,
      billingType: input.method,
      valueCents: input.amountCents,
      dueDate: requestedDueDate,
      description: input.description || context.description,
      externalReference,
      ...(fine > 0 ? { fineBasisPoints: fine } : {}),
      ...(interest > 0 ? { interestMonthlyBasisPoints: interest } : {}),
      idempotencyKey: `flow-charge:${charge.id}${idempotencySuffix}`,
    });
  let payment: AsaasPayment;
  try {
    try {
      payment = await createFor(asaasCustomer.id);
    } catch (error) {
      // Cliente gravado para a pessoa que o Asaas não reconhece mais (removido
      // na conta): marca STALE, cria/acha outro pelo CPF e tenta uma vez.
      if (!asaasCustomer.cached || !isUnknownAsaasCustomerError(error)) throw error;
      await asaasCustomer.markStale?.();
      asaasCustomer = await resolveAsaasCustomer(deps, input, context, true);
      payment = await createFor(asaasCustomer.id);
    }
  } catch (error) {
    if (asaasErrorCode(error) === "asaas_reference_conflict") {
      // Cobrança viva no Asaas com outro valor e sem registro local aberto.
      throw new AsaasRoutingError(
        "Já existe outra cobrança desta parcela no Asaas com valor diferente. Procure o atendimento.",
      );
    }
    throw error;
  }
  if (!payment.id) throw new Error("Asaas não devolveu o identificador da cobrança.");
  ensureNotPaid(payment);
  if (payment.valueCents !== input.amountCents) {
    throw new AsaasRoutingError(
      "Já existe outra cobrança desta parcela no Asaas com valor diferente. Procure o atendimento.",
    );
  }
  if (payment.billingType !== input.method && payment.billingType !== "UNDEFINED") {
    throw new AsaasRoutingError(
      "Já existe uma cobrança desta parcela no Asaas em outra forma de pagamento.",
    );
  }

  const details = await fetchChargeDetails(deps.asaas, payment, input.method);
  const dueDate = payment.dueDate || requestedDueDate;
  await deps.store.saveAsaasCharge(charge.id, {
    ...details,
    externalId: payment.id,
    externalCustomerId: asaasCustomer.id,
    asaasStatus: String(payment.status ?? "PENDING"),
    dueDate,
    externalReference,
    billingType: input.method,
  });

  return {
    ...details,
    chargeId: charge.id,
    externalId: payment.id,
    status: "PENDING",
    amountCents: input.amountCents.toString(),
    dueDate,
    reused: false,
  };
}

// Vencimento da cobrança no Asaas: o da parcela, se ainda não passou; senão hoje.
export function asaasDueDate(receivableDueDate: unknown, today: string): string {
  const due = String(receivableDueDate ?? "").slice(0, 10);
  return /^\d{4}-\d{2}-\d{2}$/.test(due) && due > today ? due : today;
}

function basisPoints(value: unknown): number | undefined {
  if (value === null || value === undefined || value === "") return undefined;
  const parsed = Number(value);
  return Number.isFinite(parsed) && parsed >= 0 ? Math.round(parsed) : undefined;
}

// Termos de atraso gravados no cadastro da cobrança. Aceita o formato novo da
// frente 6 (mora mensal) e cai para a coluna diária legada (x30) quando ausente.
export function lateTermsFromRow(row: Record<string, unknown>): ChargeLateTerms {
  const snapshot = asRecord(row.terms_snapshot) ?? {};
  const nested = asRecord(snapshot.chargeTerms) ?? asRecord(snapshot.terms) ?? {};
  const lateFee =
    basisPoints(row.late_fee_basis_points) ??
    basisPoints(snapshot.lateFeeBasisPoints) ??
    basisPoints(nested.lateFeeBasisPoints) ??
    0;
  const daily = basisPoints(row.daily_interest_basis_points);
  // Plano legado (late_interest_mode DAILY_SIMPLE, 202610170003): a coluna
  // mensal fica 0 e a mora vem da diária x30, como app.receivable_plan_charge_terms.
  if (String(row.late_interest_mode ?? "") === "DAILY_SIMPLE") {
    return { lateFeeBasisPoints: lateFee, lateInterestMonthlyBasisPoints: (daily ?? 0) * 30 };
  }
  const monthly =
    basisPoints(row.late_interest_monthly_basis_points) ??
    basisPoints(snapshot.lateInterestMonthlyBasisPoints) ??
    basisPoints(nested.lateInterestMonthlyBasisPoints);
  return {
    lateFeeBasisPoints: lateFee,
    lateInterestMonthlyBasisPoints: monthly ?? (daily !== undefined ? daily * 30 : 0),
  };
}

// Descrição da cobrança de uma parcela de plano (receivable_plans). Cobrança
// avulsa (STANDALONE_CHARGE, 202610170011) usa a descrição do plano; parcela
// EARLY_PAYOFF é a quitação antecipada.
export function installmentChargeDescription(
  plan: Record<string, unknown>,
  installment: Record<string, unknown>,
): string {
  const sequence = String(installment.sequence ?? "").trim();
  if (String(installment.installment_kind ?? "") === "EARLY_PAYOFF") {
    return "Quitação antecipada";
  }
  if (String(plan.schedule_type ?? "") === "STANDALONE_CHARGE") {
    const description = String(plan.description ?? "").trim() || "Cobrança avulsa";
    return Number(plan.installment_count ?? 1) > 1
      ? `${description} — parcela ${sequence}`
      : description;
  }
  return `Parcela ${sequence}`.trim();
}

function toLocalCharge(row: Record<string, unknown>): LocalCharge {
  return {
    id: String(row.id),
    organizationId: String(row.organization_id),
    provider: String(row.provider ?? ""),
    externalId: row.external_id ? String(row.external_id) : null,
    externalCustomerId: row.external_customer_id ? String(row.external_customer_id) : null,
    method: String(row.method) === "BOLETO" ? "BOLETO" : "PIX",
    status: String(row.status ?? ""),
    amountCents: BigInt(String(row.amount_cents ?? 0)),
    dueDate: String(row.due_date ?? "").slice(0, 10),
    providerPayload: asRecord(row.provider_payload) ?? {},
  };
}

const chargeColumns =
  "id,organization_id,provider,external_id,external_customer_id,method,status,amount_cents,due_date,provider_payload";

async function decryptedValue(
  ciphertext: unknown,
  encryptionKey: string,
  field = "value",
): Promise<string | undefined> {
  if (typeof ciphertext !== "string" || !ciphertext) return undefined;
  const decoded = await decryptJson(ciphertext, encryptionKey);
  return String(decoded[field] ?? "") || undefined;
}

// Implementação do store sobre as tabelas do Flow (service role).
export function supabaseAsaasChargeStore(
  client: ServiceClientLike,
  encryptionKey: string,
): AsaasChargeStore {
  async function invoiceIdFor(ref: ReceivableRef): Promise<string | null> {
    const table =
      ref.receivableSource === "UNIVERSAL" ? "receivable_obligations" : "receivable_installments";
    const { data, error } = await client
      .from(table)
      .select("invoice_id")
      .eq("id", ref.receivableId)
      .eq("organization_id", ref.organizationId)
      .maybeSingle();
    if (error) throw new Error("Não foi possível consultar a parcela.");
    return data?.invoice_id ? String(data.invoice_id) : null;
  }

  return {
    async getCharge(chargeId) {
      const { data, error } = await client
        .from("charges")
        .select(chargeColumns)
        .eq("id", chargeId)
        .single();
      if (error || !data) throw new Error("Cobrança local não encontrada.");
      return toLocalCharge(data as Record<string, unknown>);
    },

    async listOpenCharges(input) {
      const invoiceId = await invoiceIdFor(input);
      if (!invoiceId) return [];
      const { data, error } = await client
        .from("charges")
        .select(chargeColumns)
        .eq("organization_id", input.organizationId)
        .eq("invoice_id", invoiceId)
        .in("status", ["CREATED", "REGISTERED", "PENDING"]);
      if (error) throw new Error("Não foi possível consultar cobranças abertas.");
      return ((data ?? []) as Array<Record<string, unknown>>).map(toLocalCharge);
    },

    async getReceivableContext(input) {
      if (input.receivableSource === "UNIVERSAL") {
        const { data: obligation, error } = await client
          .from("receivable_obligations")
          .select("id,sequence,description,billing_agreement_id")
          .eq("id", input.receivableId)
          .eq("organization_id", input.organizationId)
          .single();
        if (error || !obligation) throw new Error("Recebível não encontrado.");
        const { data: agreement, error: agreementError } = await client
          .from("billing_agreements")
          .select("*")
          .eq("id", obligation.billing_agreement_id)
          .eq("organization_id", input.organizationId)
          .single();
        if (agreementError || !agreement) throw new Error("Contrato do recebível não encontrado.");
        const counterpartyId = agreement.counterparty_id ? String(agreement.counterparty_id) : null;
        // Família (planos): sem counterparty, quem paga é a pessoa titular.
        const householdId =
          !counterpartyId && agreement.household_id ? String(agreement.household_id) : null;
        let payerPersonId: string | null = null;
        if (householdId) {
          const { data: household, error: householdError } = await client
            .from("households")
            .select("id,primary_person_id")
            .eq("id", householdId)
            .eq("organization_id", input.organizationId)
            .maybeSingle();
          if (householdError) throw new Error("Não foi possível consultar a família do contrato.");
          payerPersonId = household?.primary_person_id ? String(household.primary_person_id) : null;
        }
        return {
          counterpartyId,
          terms: lateTermsFromRow(agreement as Record<string, unknown>),
          description: `${String(agreement.number ?? "Contrato")} — ${String(
            obligation.description ?? `parcela ${String(obligation.sequence ?? "")}`,
          )}`,
          ...(householdId ? { householdId, payerPersonId } : {}),
        };
      }

      const { data: installment, error } = await client
        .from("receivable_installments")
        .select("id,sequence,receivable_plan_id,installment_kind")
        .eq("id", input.receivableId)
        .eq("organization_id", input.organizationId)
        .single();
      if (error || !installment) throw new Error("Parcela não encontrada.");
      const { data: plan, error: planError } = await client
        .from("receivable_plans")
        .select("*")
        .eq("id", installment.receivable_plan_id)
        .eq("organization_id", input.organizationId)
        .single();
      if (planError || !plan) throw new Error("Plano de recebíveis não encontrado.");
      return {
        counterpartyId: plan.counterparty_id ? String(plan.counterparty_id) : null,
        terms: lateTermsFromRow(plan as Record<string, unknown>),
        description: installmentChargeDescription(
          plan as Record<string, unknown>,
          installment as Record<string, unknown>,
        ),
      };
    },

    async getBillingCustomer(organizationId, counterpartyId) {
      const { data, error } = await client
        .from("counterparties")
        .select(
          "id,display_name,legal_name,encrypted_private_data,billing_email_ciphertext,billing_contact_ciphertext",
        )
        .eq("id", counterpartyId)
        .eq("organization_id", organizationId)
        .single();
      if (error || !data) throw new AsaasRoutingError("Cadastro do cliente não encontrado.");
      const cpfCnpj = String(
        (await decryptedValue(data.encrypted_private_data, encryptionKey, "identifier")) ?? "",
      ).replace(/\D/g, "");
      if (cpfCnpj.length !== 11 && cpfCnpj.length !== 14) {
        throw new AsaasRoutingError("Cadastro do cliente sem CPF ou CNPJ válido.");
      }
      const email = await decryptedValue(data.billing_email_ciphertext, encryptionKey);
      const phone = (await decryptedValue(data.billing_contact_ciphertext, encryptionKey))?.replace(
        /\D/g,
        "",
      );
      return {
        counterpartyId,
        name: String(data.legal_name || data.display_name || "Cliente"),
        cpfCnpj,
        ...(email ? { email } : {}),
        ...(phone ? { mobilePhone: phone } : {}),
      };
    },

    async saveAsaasCharge(chargeId, input) {
      const encrypt = async (value: string | undefined) =>
        value ? await encryptJson({ value }, encryptionKey) : null;
      const { error } = await client
        .from("charges")
        .update({
          provider: "ASAAS",
          external_id: input.externalId,
          external_customer_id: input.externalCustomerId || null,
          status: "PENDING",
          due_date: input.dueDate,
          payment_url_ciphertext: await encrypt(input.paymentUrl),
          pix_copy_paste_ciphertext: await encrypt(input.pixCopyPaste),
          // Para o portal, o "código do boleto" é a linha digitável.
          boleto_barcode_ciphertext: await encrypt(input.boletoDigitableLine),
          provider_payload: {
            gateway: "ASAAS",
            asaasPaymentId: input.externalId,
            asaasStatus: input.asaasStatus,
            billingType: input.billingType,
            dueDate: input.dueDate,
            externalReference: input.externalReference,
            ...(input.pixExpiresAt ? { pixExpiresAt: input.pixExpiresAt } : {}),
            ...(input.pixQrCodeImage
              ? { pixQrCodeCiphertext: await encrypt(input.pixQrCodeImage) }
              : {}),
            ...(input.boletoBarCode
              ? { boletoBarCodeCiphertext: await encrypt(input.boletoBarCode) }
              : {}),
            ...(input.invoiceUrl ? { invoiceUrlCiphertext: await encrypt(input.invoiceUrl) } : {}),
            ...(input.bankSlipUrl
              ? { bankSlipUrlCiphertext: await encrypt(input.bankSlipUrl) }
              : {}),
          },
          updated_at: new Date().toISOString(),
        })
        .eq("id", chargeId);
      if (error) throw new Error("Não foi possível gravar a cobrança emitida no Asaas.");
    },

    async cancelCharge(chargeId) {
      const { error } = await client
        .from("charges")
        .update({ status: "CANCELLED", updated_at: new Date().toISOString() })
        .eq("id", chargeId);
      if (error) throw new Error("Não foi possível cancelar a cobrança anterior.");
    },

    async getPayerBillingCustomer(organizationId, personId) {
      const { data: person, error } = await client
        .from("people")
        .select("id,full_name,status")
        .eq("id", personId)
        .eq("organization_id", organizationId)
        .maybeSingle();
      if (error) throw new Error("Não foi possível consultar o titular.");
      if (!person || String(person.status ?? "") !== "ACTIVE") {
        throw new AsaasRoutingError("Cadastro do titular não encontrado ou inativo.");
      }
      let cpf: string;
      try {
        // Só service_role; cada leitura fica em audit_logs (finalidade ASAAS_CUSTOMER).
        cpf = await revealPersonCpf(
          client as Parameters<typeof revealPersonCpf>[0],
          { organizationId, personId, purpose: "ASAAS_CUSTOMER" },
          encryptionKey,
        );
      } catch {
        throw new AsaasRoutingError("Cadastro do titular sem CPF válido.");
      }
      const { data: contacts, error: contactError } = await client
        .from("person_contacts")
        .select("value_ciphertext,is_primary,created_at")
        .eq("organization_id", organizationId)
        .eq("person_id", personId)
        .eq("kind", "EMAIL");
      if (contactError) throw new Error("Não foi possível consultar o e-mail do titular.");
      const ordered = ((contacts ?? []) as Array<Record<string, unknown>>).sort(
        (a, b) =>
          Number(b.is_primary === true) - Number(a.is_primary === true) ||
          String(b.created_at ?? "").localeCompare(String(a.created_at ?? "")),
      );
      let email: string | undefined;
      for (const contact of ordered) {
        try {
          const value = (await decryptedValue(contact.value_ciphertext, encryptionKey))?.trim();
          if (value && /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(value)) {
            email = value;
            break;
          }
        } catch {
          // Contato ilegível: tenta o próximo; e-mail é opcional no Asaas.
        }
      }
      return {
        personId,
        name: String(person.full_name || "Cliente"),
        cpfCnpj: cpf,
        ...(email ? { email } : {}),
      };
    },

    async findPayerAsaasCustomer(organizationId, personId, environment) {
      const { data, error } = await client
        .from("person_gateway_customers")
        .select("external_customer_id,status")
        .eq("organization_id", organizationId)
        .eq("person_id", personId)
        .eq("provider", "ASAAS")
        .eq("environment", environment)
        .eq("status", "ACTIVE")
        .maybeSingle();
      if (error) throw new Error("Não foi possível consultar o cliente Asaas do titular.");
      return data?.external_customer_id ? String(data.external_customer_id) : null;
    },

    async savePayerAsaasCustomer(organizationId, personId, environment, customerId) {
      const { error } = await client.from("person_gateway_customers").upsert(
        {
          organization_id: organizationId,
          person_id: personId,
          provider: "ASAAS",
          environment,
          external_customer_id: customerId,
          status: "ACTIVE",
          updated_at: new Date().toISOString(),
        },
        { onConflict: "organization_id,person_id,provider,environment" },
      );
      if (error) throw new Error("Não foi possível gravar o cliente Asaas do titular.");
    },

    async markPayerAsaasCustomerStale(organizationId, personId, environment, customerId) {
      const { error } = await client
        .from("person_gateway_customers")
        .update({ status: "STALE", updated_at: new Date().toISOString() })
        .eq("organization_id", organizationId)
        .eq("person_id", personId)
        .eq("provider", "ASAAS")
        .eq("environment", environment)
        .eq("external_customer_id", customerId);
      if (error) throw new Error("Não foi possível atualizar o cliente Asaas do titular.");
    },
  };
}

// Formato da resposta do portal ao emitir/consultar pagamento, igual para
// ASAAS e PAGLOG (contrato com a tela pública de segunda via). Centavos em string.
export interface PortalPaymentView {
  gateway: PaymentGateway;
  installmentId: string;
  dueDate: string;
  amounts: {
    originalCents: string;
    discountCents: string;
    lateFeeCents: string;
    lateInterestCents: string;
    totalCents: string;
  };
  pix?: { payload: string; encodedImage?: string; expiresAt?: string };
  boleto?: { identificationField: string; barCode?: string; bankSlipUrl?: string };
  invoiceUrl?: string;
}

export interface PortalPaymentViewInput {
  gateway: PaymentGateway;
  installmentId: string;
  dueDate: string;
  // calculation_snapshot da solicitação de segunda via.
  snapshot: Record<string, unknown>;
  totalCents?: string;
  pixPayload?: string;
  pixEncodedImage?: string;
  pixExpiresAt?: string;
  boletoIdentificationField?: string;
  boletoBarCode?: string;
  bankSlipUrl?: string;
  invoiceUrl?: string;
}

function centsString(value: unknown): string {
  const text = String(value ?? "").trim();
  return /^-?\d+$/.test(text) ? BigInt(text).toString() : "0";
}

export function portalPaymentView(input: PortalPaymentViewInput): PortalPaymentView {
  const snapshot = input.snapshot;
  const view: PortalPaymentView = {
    gateway: input.gateway,
    installmentId: input.installmentId,
    dueDate: String(input.dueDate ?? "").slice(0, 10),
    amounts: {
      originalCents: centsString(snapshot.originalAmountCents),
      discountCents: centsString(snapshot.discountCents),
      lateFeeCents: centsString(snapshot.lateFeeCents),
      lateInterestCents: centsString(snapshot.interestCents),
      totalCents: centsString(input.totalCents ?? snapshot.updatedAmountCents),
    },
  };
  if (input.pixPayload) {
    view.pix = {
      payload: input.pixPayload,
      ...(input.pixEncodedImage ? { encodedImage: input.pixEncodedImage } : {}),
      ...(input.pixExpiresAt ? { expiresAt: input.pixExpiresAt } : {}),
    };
  }
  if (input.boletoIdentificationField) {
    view.boleto = {
      identificationField: input.boletoIdentificationField,
      ...(input.boletoBarCode ? { barCode: input.boletoBarCode } : {}),
      ...(input.bankSlipUrl ? { bankSlipUrl: input.bankSlipUrl } : {}),
    };
  }
  if (input.invoiceUrl) view.invoiceUrl = input.invoiceUrl;
  return view;
}
