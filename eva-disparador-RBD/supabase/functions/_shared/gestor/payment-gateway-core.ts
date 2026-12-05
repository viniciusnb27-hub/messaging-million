// Núcleo da cobrança do GestorFlow, sem nada de provedor específico.
//
// Contrato que todo provedor implementa (PaymentProviderAdapter): carregar a
// credencial da organização, preparar e emitir a cobrança, cancelar, dizer se a
// falha vale retry, dar baixa no evento recebido (settle) e, se o provedor
// manda webhook, interpretar, autenticar e rotear para a organização.
//
// Este arquivo não importa nenhum adapter (evita ciclo); o registro dos
// provedores fica em payment-gateway.ts.
//
// Credencial: sempre do Vault da organização, pela convenção
//   segredos  gestor_<provedor>_api_key:<org> e gestor_<provedor>_webhook_token:<org>
//   leitura   gestor.<provedor>_credentials_for(target_organization_id)
// Nunca de variável de ambiente: no projeto da EVA as variáveis de provedor
// pertencem à própria EVA/MobiMedical e não servem a um cliente do GestorFlow.

export type PaymentMethod = "PIX" | "BOLETO";
export type ReceivableSource = "LEGACY_ASSET" | "UNIVERSAL";

export interface ReceivableRef {
  organizationId: string;
  receivableSource: ReceivableSource;
  receivableId: string;
}

// Interface mínima do cliente Supabase usada aqui. Mantida solta para aceitar o
// SupabaseClient real sem importar esm.sh (os testes rodam sem rede).
// deno-lint-ignore no-explicit-any
type AnyFunction = (...args: any[]) => any;
export interface ServiceClientLike {
  rpc: AnyFunction;
  from: AnyFunction;
}

interface RpcError {
  code?: string;
  message?: string;
}

interface RpcResult {
  data: unknown;
  error: RpcError | null;
}

// Erro de negócio da cobrança: mensagem segura para o cliente final e sem retry
// automático. Cada adapter pode especializar (ex.: AsaasRoutingError).
export class PaymentRoutingError extends Error {
  readonly retryable = false;
  constructor(message: string) {
    super(message);
    this.name = "PaymentRoutingError";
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

// Chama o wrapper do schema `gestor` (o cliente já usa db.schema = "gestor";
// gestor_private não é exposto pela API). Devolve `missing` quando o wrapper
// não existe, para o chamador decidir o padrão de compatibilidade.
export async function callGestorFunction(
  client: ServiceClientLike,
  name: string,
  args: Record<string, unknown>,
): Promise<{ data: unknown; missing: boolean }> {
  const result = (await client.rpc(name, args)) as RpcResult;
  if (!result.error) return { data: result.data, missing: false };
  if (!routineIsMissing(result.error)) {
    throw new Error(`Falha ao consultar ${name} (${result.error.code ?? "erro"}).`);
  }
  return { data: null, missing: true };
}

export function asRecord(value: unknown): Record<string, unknown> | null {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : null;
}

// Nomes dos segredos do Vault de um provedor para uma organização.
export function vaultCredentialNames(
  providerCode: string,
  organizationId: string,
): { apiKey: string; webhookToken: string } {
  const provider = providerCode.toLowerCase();
  return {
    apiKey: `gestor_${provider}_api_key:${organizationId}`,
    webhookToken: `gestor_${provider}_webhook_token:${organizationId}`,
  };
}

// Wrapper SQL que lê os segredos do Vault do provedor (service role).
export function vaultCredentialsFunction(providerCode: string): string {
  return `${providerCode.toLowerCase()}_credentials_for`;
}

// Credencial da organização no Vault, pela convenção acima. null sem credencial
// (ou sem o wrapper SQL): o chamador falha fechado.
export async function loadVaultCredentials(
  client: ServiceClientLike,
  providerCode: string,
  organizationId: string,
): Promise<Record<string, unknown> | null> {
  const result = await callGestorFunction(client, vaultCredentialsFunction(providerCode), {
    target_organization_id: organizationId,
  });
  const record = asRecord(result.data);
  return typeof record?.apiKey === "string" && record.apiKey ? record : null;
}

// Status locais de cobrança ainda viva (mesmo critério de listOpenCharges, mais
// EXPIRED: o gateway pode manter a cobrança vencida aberta).
export const LOCAL_OPEN_CHARGE_STATUSES = ["CREATED", "REGISTERED", "PENDING", "EXPIRED"];

// Evento do outbox (destino = código do provedor) que pede o cancelamento de uma
// cobrança cuja parcela foi cancelada no Flow. Enfileirado pela migration
// 202610170022 quando uma parcela de caução da locação já emitida é cancelada.
export const CHARGE_CANCELLATION_EVENT = "CHARGE_CANCELLATION_REQUESTED";

export type ChargeCancellationOutcome =
  // cobrança cancelada no gateway e localmente
  | "CANCELLED_IN_GATEWAY"
  // já excluída ou encerrada sem pagamento no gateway; só a cobrança local muda
  | "ALREADY_CLOSED_IN_GATEWAY"
  // nunca chegou ao gateway; só a cobrança local muda
  | "CANCELLED_LOCALLY"
  // cobrança local já não estava aberta; nada muda
  | "NOT_OPEN";

// Dependências comuns de uma chamada ao provedor.
export interface ProviderContext {
  client: ServiceClientLike;
  encryptionKey: string;
  // Credencial do Vault no formato do adapter (loadCredentials); null sem ela.
  credentials: unknown | null;
}

export interface PrepareIssueInput extends ReceivableRef {
  method: PaymentMethod;
  amountCents: bigint;
}

export interface IssueChargeInput extends ReceivableRef {
  chargeId: string;
  method: PaymentMethod;
  amountCents: bigint;
  // Vencimento no gateway; sem valor, usa o vencimento da cobrança local.
  dueDate?: string;
  idempotencyKey: string;
  // Multa já embutida no valor atualizado (parcela vencida): não repetir.
  lateFeeAlreadyApplied: boolean;
  counterpartyId?: string | null;
  // Pessoa titular que paga (família sem counterparty). Sem valor, vem do contexto.
  payerPersonId?: string | null;
  description?: string;
}

export interface IssuedCharge {
  // false: provedor sem gateway externo (nada foi emitido fora do Flow).
  issued: boolean;
  reused: boolean;
  // Id da cobrança no gateway externo (nunca dado pessoal).
  externalId?: string;
}

// Resultado da baixa de um evento do provedor (integration-worker).
export interface SettlementResult {
  duplicate: boolean;
  // Pagamento universal registrado: o worker avisa a EVA.
  universalPaymentConfirmed?: {
    receivableObligationId: string;
    externalChargeId: string;
    amountCents: unknown;
  };
}

/**
 * MATCH/MISMATCH: a organização tem token próprio no Vault.
 * TOKEN_REQUIRED: tem conta própria no provedor (chave no Vault) mas nenhum
 * token de webhook cadastrado. NOT_CONFIGURED: sem token. No GestorFlow do
 * projeto da EVA não existe token geral: TOKEN_REQUIRED e NOT_CONFIGURED
 * deixam o webhook indisponível (503).
 */
export type OrganizationTokenVerification =
  | "MATCH"
  | "MISMATCH"
  | "TOKEN_REQUIRED"
  | "NOT_CONFIGURED"
  | "UNKNOWN_ORGANIZATION";

/** Conferência do evento na API do provedor antes de gravar (e de qualquer baixa). */
export type PaymentWebhookConfirmation<Event> =
  | { ok: true; event: Event }
  | { ok: false; reason: string };

export type PaymentWebhookParse<Event> =
  | { kind: "ROUTED"; organizationId: string | null; event: Event }
  // Evento de outra origem na mesma conta do provedor: descartado sem guardar.
  | { kind: "UNROUTED"; reason: string };

export type PaymentWebhookReceipt = { duplicate: boolean; ignored: boolean };

// Webhook do provedor: interpretar o corpo, ler a credencial enviada, conferir
// contra o Vault da organização (no SQL) e gravar no inbox. O handler HTTP
// comum fica em payment-webhook.ts.
export interface PaymentWebhookAdapter<Event = unknown> {
  maxBodyBytes: number;
  parse(body: unknown): PaymentWebhookParse<Event>;
  readCredential(request: Request): string | null;
  verify(
    client: ServiceClientLike,
    organizationId: string,
    suppliedCredential: string,
  ): Promise<OrganizationTokenVerification>;
  /**
   * Opcional: lê a cobrança na API do provedor com a credencial do Vault da
   * organização e devolve o evento com os dados da API. ok=false: a API não
   * confirma, nada é gravado. Lança quando a API/credencial não responde (503).
   */
  confirm?(
    client: ServiceClientLike,
    organizationId: string,
    event: Event,
  ): Promise<PaymentWebhookConfirmation<Event>>;
  receive(
    client: ServiceClientLike,
    organizationId: string,
    event: Event,
  ): Promise<PaymentWebhookReceipt>;
}

export interface PaymentProviderAdapter {
  // Valor de gestor.payment_gateway_settings.gateway, charges.provider e
  // integration_outbox.destination / integration_inbox.provider.
  readonly code: string;
  // Nome para mensagens ao cliente final.
  readonly displayName: string;
  // false: sem gateway externo (MANUAL): emissão no-op, sem credencial.
  readonly external: boolean;
  // Credencial do Vault da organização (ver loadVaultCredentials); null sem ela.
  loadCredentials(
    client: ServiceClientLike,
    organizationId: string,
    settings: Record<string, unknown> | null,
  ): Promise<unknown | null>;
  // Vencimento da cobrança a emitir.
  dueDateFor(receivableDueDate: unknown, today: string): string;
  // Antes da cobrança local: reaproveita ou cancela cobrança anterior da parcela.
  prepareIssue(context: ProviderContext, input: PrepareIssueInput): Promise<void>;
  // Emite (ou reaproveita) a cobrança local já criada pelo comando SQL.
  issueCharge(context: ProviderContext, input: IssueChargeInput): Promise<IssuedCharge>;
  cancelCharge(
    context: ProviderContext,
    input: { organizationId: string; chargeId: string },
  ): Promise<ChargeCancellationOutcome>;
  // Falha que vale tentar de novo pelo outbox?
  isRetryableFailure(error: unknown): boolean;
  // Baixa/reconciliação de um evento do inbox com provider = code.
  settle?(client: ServiceClientLike, event: Record<string, unknown>): Promise<SettlementResult>;
  // deno-lint-ignore no-explicit-any
  webhook?: PaymentWebhookAdapter<any>;
}

// Formato da resposta do portal ao emitir/consultar pagamento, igual para todo
// provedor (contrato com a tela pública de segunda via). Centavos em string.
export interface PortalPaymentView {
  gateway: string;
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
  gateway: string;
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
