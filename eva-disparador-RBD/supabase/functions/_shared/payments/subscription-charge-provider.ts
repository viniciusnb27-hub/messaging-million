import { asaasCustomerLock } from "../asaas-customer.ts";
import { asaasDefaultAccountToken } from "../asaas-runtime-token.ts";
import {
  cancelAsaasSubscription,
  readAsaasSubscriptionCancellation,
  updateAsaasSubscriptionValue,
} from "../finance-contract-provider.ts";
import {
  type AsaasPaymentPix,
  isAsaasPatientSubscriptionExternalEffectPossible,
  issueAsaasPatientSubscription,
  type PatientSubscriptionInput,
  type PatientSubscriptionReceipt,
  readAsaasPaymentPixQrCode,
  reconcileAsaasPatientSubscription,
} from "../finance-patient-subscription.ts";
import { BankingInvalidRequestError, BankingUnavailableError } from "./banking-provider.ts";
import type { ChargeRoute } from "./charge-routing.ts";
import {
  GATEWAY_CONNECTIONS,
  openPaglogProvider,
  openStarkProvider,
  type PaglogConnectionOpener,
  type StarkConnectionOpener,
} from "./gateway-connections.ts";
import {
  type BillingEnvironment,
  type GatewayCode,
  paymentProviderFor,
} from "./gateway-routing.ts";
import { PaglogRejectedError } from "./paglog-client.ts";
import { PaglogBlockedError } from "./paglog-provider.ts";
import type {
  ChargeResult,
  PaymentCustomerInput,
  PaymentMethod,
  PaymentProvider,
} from "./payment-provider.ts";
import { StarkConfigError, StarkRejectedError } from "./stark-client.ts";
import { StarkKeyFormatError } from "./stark-ecdsa.ts";
import { StarkBlockedError } from "./stark-provider.ts";

// Contrato que o checkout usa para cobrar: a credencial já vem presa à conta da rota. Provedor
// novo (Paglog, Stark, InfinitePay, C6) entra com uma linha em CHARGE_PROVIDERS, sem mudar o
// checkout. A Paglog só fala com a API quando GATEWAY_CONNECTIONS tem a conexão dela; sem conexão
// fica bloqueada. Mesmo conectada não faz assinatura, porque a API não tem recorrência: só
// cobrança avulsa, por chargeOnce.

export type SubscriptionChargeInput = Omit<PatientSubscriptionInput, "token">;

/** storeId prende o cliente do provedor à loja: o documento digitado nunca alcança outra origem. */
export type SubscriptionIssueInput = SubscriptionChargeInput & { storeId: string };

export type OneOffChargeInput = Omit<SubscriptionChargeInput, "billingType"> & {
  method?: PaymentMethod;
  description?: string;
};

export type OneOffChargeReceipt = {
  chargeId: string;
  customerId: string;
  paymentUrl: string | null;
  pixCopyPaste: string | null;
  boletoBarcode: string | null;
};

export interface SubscriptionChargeProvider {
  issue(input: SubscriptionIssueInput): Promise<PatientSubscriptionReceipt>;
  reconcile(
    input: SubscriptionChargeInput & { subscriptionId?: string },
  ): Promise<PatientSubscriptionReceipt | null>;
  /** Never throws; null when the QR code is unavailable. */
  readPix(paymentId: string): Promise<AsaasPaymentPix | null>;
  cancel(subscriptionId: string): Promise<"CANCELLED">;
  /** Antes de repetir um DELETE incerto: CANCELLED já fechou; ACTIVE pode repetir. */
  readCancellation(input: {
    subscriptionId: string;
    customerId: string | null;
    externalReference: string;
  }): Promise<"CANCELLED" | "ACTIVE">;
  /** Troca de plano: o valor novo vale para as próximas cobranças. Repetir é seguro. */
  updateValue(input: {
    subscriptionId: string;
    customerId: string | null;
    externalReference: string;
    amountCents: number;
  }): Promise<"UPDATED" | "UNKNOWN">;
  externalEffectPossible(error: unknown): boolean;
  /** O provedor recusou sem nenhuma chamada externa: para o checkout, provedor indisponível. */
  providerBlocked?(error: unknown): boolean;
  /** false: a API não tem recorrência. O checkout recusa antes do lease, sem chamar o provedor. */
  supportsRecurrence?: false;
  /** Cobrança avulsa. Quem chama guarda o resultado: ver issueGatewayCharge. */
  chargeOnce?(input: OneOffChargeInput): Promise<OneOffChargeReceipt>;
}

type FetchLike = typeof fetch;

type RpcClient = {
  rpc: (
    fn: string,
    args?: Record<string, unknown>,
  ) => PromiseLike<{ data: unknown; error: unknown }>;
};

export function asaasSubscriptionChargeProvider(
  token: string,
  service: RpcClient,
  fetcher: FetchLike = fetch,
): SubscriptionChargeProvider {
  return {
    issue: ({ storeId, ...input }) =>
      issueAsaasPatientSubscription(
        { ...input, token },
        fetcher,
        asaasCustomerLock(service, token, input.customer.document, `mobipedidos:${storeId}:`),
        { ownCustomersOnly: true },
      ),
    reconcile: (input) =>
      reconcileAsaasPatientSubscription({ ...input, token }, fetcher, {
        unissuableIsUnknown: true,
      }),
    readPix: async (paymentId) => {
      try {
        return await readAsaasPaymentPixQrCode({ token, paymentId }, fetcher);
      } catch {
        return null;
      }
    },
    cancel: (subscriptionId) => cancelAsaasSubscription({ token, subscriptionId }, fetcher),
    readCancellation: ({ subscriptionId, customerId, externalReference }) =>
      readAsaasSubscriptionCancellation(
        { token, subscriptionId, providerCustomerId: customerId, externalReference },
        fetcher,
      ),
    updateValue: async ({ subscriptionId, customerId, externalReference, amountCents }) => {
      const result = await updateAsaasSubscriptionValue(
        {
          token,
          subscriptionId,
          providerCustomerId: customerId,
          externalReference,
          amountCents,
        },
        fetcher,
      );
      return result.outcome === "UPDATED" ? "UPDATED" : "UNKNOWN";
    },
    externalEffectPossible: isAsaasPatientSubscriptionExternalEffectPossible,
  };
}

/** Falhou depois de falar com o provedor: a cobrança pode existir. Só reconciliar, nunca repetir. */
export class ChargeProviderUncertainError extends Error {
  constructor() {
    super("charge_provider_outcome_uncertain");
    this.name = "ChargeProviderUncertainError";
  }
}

/** Recusa firme, ou falha antes do envio: a cobrança com certeza não existe. */
export class ChargeProviderRefusedError extends Error {
  constructor() {
    super("charge_provider_refused");
    this.name = "ChargeProviderRefusedError";
  }
}

export const isProviderBlocked = (error: unknown): boolean =>
  error instanceof PaglogBlockedError || error instanceof StarkBlockedError;

const chargeNotCreated = (error: unknown): boolean =>
  error instanceof PaglogRejectedError ||
  error instanceof StarkRejectedError ||
  error instanceof StarkConfigError ||
  error instanceof StarkKeyFormatError ||
  error instanceof BankingInvalidRequestError ||
  error instanceof BankingUnavailableError;

/**
 * Troca o documento por um token de uso único, só em memória e só nesta abertura do provedor. O
 * documento não entra em PaymentCustomerInput, que pode acabar em log, payload ou `raw`.
 */
export interface TaxIdVault {
  tokenFor(document: string): string;
  resolve(token: string): Promise<string>;
}

export function createTaxIdVault(): TaxIdVault {
  const documents = new Map<string, string>();
  return {
    tokenFor(document) {
      const token = `tax-id:${crypto.randomUUID()}`;
      documents.set(token, document);
      return token;
    },
    resolve(token) {
      const document = documents.get(token);
      documents.delete(token);
      return document === undefined
        ? Promise.reject(new BankingInvalidRequestError("Token de documento desconhecido."))
        : Promise.resolve(document);
    },
  };
}

/** Erro cru de provedor nunca sobe: pode levar corpo de resposta ou dado do cliente. */
async function providerCall<T>(call: () => Promise<T>): Promise<T> {
  try {
    return await call();
  } catch (error) {
    if (isProviderBlocked(error)) throw error;
    throw new ChargeProviderUncertainError();
  }
}

// Um cliente por cobrança, pela referência: o documento digitado nunca alcança outra loja, e a
// mesma chave devolve o mesmo cliente na reconciliação.
function providerCustomer(
  input: Omit<SubscriptionChargeInput, "billingType">,
  taxIds: TaxIdVault,
): PaymentCustomerInput {
  return {
    idempotencyKey: `${input.externalReference}:customer`,
    internalCustomerId: input.externalReference,
    name: input.customer.legalName,
    cpfToken: taxIds.tokenFor(input.customer.document),
    phone: input.customer.phone,
    metadata: { externalReference: input.externalReference },
  };
}

function chargeReceipt(
  charge: ChargeResult,
  customerId: string,
  input: SubscriptionChargeInput,
): PatientSubscriptionReceipt {
  if (charge.amountCents !== BigInt(input.amountCents) || !charge.paymentUrl)
    throw new ChargeProviderUncertainError();
  const subscriptionId = charge.externalId;
  if (charge.status !== "PENDING" && charge.status !== "PAID" && charge.status !== "SETTLED")
    return { status: "UNKNOWN", subscriptionId, customerId, payment: null };
  return {
    status: "CREATED",
    subscriptionId,
    customerId,
    payment: {
      paymentId: charge.externalId,
      invoiceUrl: charge.paymentUrl,
      amountCents: input.amountCents,
      dueDate: charge.dueDate,
      externalReference: input.externalReference,
      customerId,
      subscriptionId,
    },
  };
}

export type ChargeAdapterOptions = {
  /** "unsupported": issue é recusado sem chamada externa e só chargeOnce cobra. */
  recurrence?: "unsupported";
  /** Mesmo cofre que o provedor usa em resolveTaxId. */
  taxIds?: TaxIdVault;
  /** Erro de bloqueio do próprio provedor, para a recusa de issue não citar outro. */
  blocked?: (method: string, detail: string) => Error;
};

/**
 * Cobrança da rota sobre PaymentProvider. O contrato de lá só conhece cobrança avulsa: aqui a
 * assinatura é uma cobrança, e o id dela responde pelos dois. Provedor sem recorrência na API
 * passa recurrence "unsupported": uma assinatura de uma cobrança só nunca renovaria.
 */
export function paymentProviderChargeProvider(
  provider: PaymentProvider,
  route: ChargeRoute,
  options: ChargeAdapterOptions = {},
): SubscriptionChargeProvider {
  const taxIds = options.taxIds ?? createTaxIdVault();
  const recurrenceUnsupported = options.recurrence === "unsupported";
  const blocked = options.blocked ?? ((method, detail) => new PaglogBlockedError(method, detail));
  return {
    ...(recurrenceUnsupported ? { supportsRecurrence: false as const } : {}),
    chargeOnce: async (input) => {
      const amountCents = BigInt(input.amountCents);
      // Falhar aqui não deixa cobrança: o pagador tem chave natural e nada foi cobrado ainda.
      const customer = await provider
        .createCustomer(providerCustomer(input, taxIds))
        .catch((error: unknown) => {
          throw isProviderBlocked(error) ? error : new ChargeProviderRefusedError();
        });
      let charge: ChargeResult;
      try {
        charge = await provider.createCharge({
          idempotencyKey: `${input.externalReference}:charge`,
          customerId: input.externalReference,
          externalCustomerId: customer.externalId,
          amountCents,
          method: input.method ?? "PIX",
          dueDate: input.dueDate,
          ...(input.description ? { description: input.description } : {}),
          allocations: [{ recipientCode: route.accountRef, amountCents }],
          metadata: { externalReference: input.externalReference },
        });
      } catch (error) {
        if (isProviderBlocked(error)) throw error;
        if (chargeNotCreated(error)) throw new ChargeProviderRefusedError();
        throw new ChargeProviderUncertainError();
      }
      if (charge.amountCents !== amountCents) throw new ChargeProviderUncertainError();
      return {
        chargeId: charge.externalId,
        customerId: customer.externalId,
        paymentUrl: charge.paymentUrl || null,
        pixCopyPaste: charge.pixCopyPaste ?? null,
        boletoBarcode: charge.boletoBarcode ?? null,
      };
    },
    issue: async (input) => {
      if (recurrenceUnsupported)
        throw blocked("issue", "a API não tem recorrência, só cobrança avulsa");
      if ((input.billingType ?? "PIX") !== "PIX") throw new Error("charge_provider_pix_only");
      const amountCents = BigInt(input.amountCents);
      return await providerCall(async () => {
        const customer = await provider.createCustomer(providerCustomer(input, taxIds));
        const charge = await provider.createCharge({
          idempotencyKey: `${input.externalReference}:charge`,
          customerId: input.externalReference,
          externalCustomerId: customer.externalId,
          amountCents,
          method: "PIX",
          dueDate: input.dueDate,
          allocations: [{ recipientCode: route.accountRef, amountCents }],
          metadata: { externalReference: input.externalReference },
        });
        return chargeReceipt(charge, customer.externalId, input);
      });
    },
    reconcile: async ({ subscriptionId, ...input }) => {
      // PaymentProvider não busca por referência. Nunca devolver null aqui: null quer dizer "não
      // existe", e o cancelamento fecharia como ABSENT uma cobrança que pode estar viva.
      if (!subscriptionId) throw new ChargeProviderUncertainError();
      return await providerCall(async () => {
        const charge = await provider.getCharge(subscriptionId);
        const customer = await provider.createCustomer(providerCustomer(input, taxIds));
        return chargeReceipt(charge, customer.externalId, input);
      });
    },
    // O contrato só traz o copia e cola, sem a imagem do QR: a loja paga pelo link da cobrança.
    readPix: () => Promise.resolve(null),
    cancel: (subscriptionId) =>
      providerCall(async () => {
        const charge = await provider.cancelCharge(subscriptionId, `${subscriptionId}:cancel`);
        if (charge.status !== "CANCELLED") throw new ChargeProviderUncertainError();
        return "CANCELLED" as const;
      }),
    readCancellation: ({ subscriptionId }) =>
      providerCall(async () =>
        (await provider.getCharge(subscriptionId)).status === "CANCELLED" ? "CANCELLED" : "ACTIVE",
      ),
    // PaymentProvider não muda valor de cobrança: a troca fica pendente até uma pessoa conferir.
    updateValue: () => Promise.resolve("UNKNOWN" as const),
    externalEffectPossible: (error) => error instanceof ChargeProviderUncertainError,
    providerBlocked: isProviderBlocked,
  };
}

/**
 * Chave da conta da rota: nunca a de outra conta. Sem chave ou fora do ambiente = null. Rota já
 * despachada lê pela cobrança: conta suspensa não vende, mas a assinatura dela precisa terminar.
 */
async function routeToken(
  service: RpcClient,
  route: ChargeRoute,
  frozenSubscriptionKey: string | null,
): Promise<string | null> {
  if (route.billingAccountId === null) {
    const { data, error } = await asaasDefaultAccountToken(service, route.receiverEmpresaId);
    return error || typeof data !== "string" || !data.trim() ? null : data.trim();
  }
  const { data, error } = frozenSubscriptionKey
    ? await service.rpc("eva_product_subscription_frozen_secret", {
        p_subscription_id: frozenSubscriptionKey,
        p_environment: route.environment,
      })
    : await service.rpc("eva_billing_account_runtime_secret", {
        p_billing_account_id: route.billingAccountId,
        p_environment: route.environment,
      });
  const account = (data ?? {}) as Record<string, unknown>;
  if (
    error ||
    account.gateway !== route.gateway ||
    account.accountRef !== route.accountRef ||
    account.empresaId !== route.receiverEmpresaId ||
    typeof account.apiKey !== "string" ||
    !account.apiKey.trim()
  )
    return null;
  return account.apiKey.trim();
}

export type ChargeProviderOpening = {
  service: RpcClient;
  route: ChargeRoute;
  /** Lê a chave da conta da rota só quando o provedor pede; null = conta não está pronta. */
  accountKey(): Promise<string | null>;
};

export type ChargeProviderOpener = (
  opening: ChargeProviderOpening,
) => SubscriptionChargeProvider | null | Promise<SubscriptionChargeProvider | null>;

export type ChargeProviderRegistry = Readonly<Record<GatewayCode, ChargeProviderOpener>>;

const paymentProviderOpener: ChargeProviderOpener = ({ route }) => {
  const provider = paymentProviderFor(route.gateway);
  return provider && paymentProviderChargeProvider(provider, route);
};

/** Provedor real da conta da rota; null quando a conexão não abre ou não é a da rota. */
export function paglogChargeOpener(open: PaglogConnectionOpener): ChargeProviderOpener {
  return async ({ service, route }) => {
    const taxIds = createTaxIdVault();
    const provider = await openPaglogProvider(
      open,
      service,
      {
        empresaId: route.receiverEmpresaId,
        environment: route.environment,
        accountRef: route.accountRef,
        billingAccountId: route.billingAccountId,
      },
      taxIds.resolve,
    );
    return (
      provider &&
      paymentProviderChargeProvider(provider, route, { recurrence: "unsupported", taxIds })
    );
  };
}

/** Como paglogChargeOpener: conexão presa à conta da rota e só cobrança avulsa. */
export function starkChargeOpener(open: StarkConnectionOpener): ChargeProviderOpener {
  return async ({ service, route }) => {
    const taxIds = createTaxIdVault();
    const provider = await openStarkProvider(
      open,
      service,
      {
        empresaId: route.receiverEmpresaId,
        environment: route.environment,
        accountRef: route.accountRef,
        billingAccountId: route.billingAccountId,
      },
      taxIds.resolve,
    );
    return (
      provider &&
      paymentProviderChargeProvider(provider, route, {
        recurrence: "unsupported",
        taxIds,
        blocked: (method, detail) => new StarkBlockedError(method, detail),
      })
    );
  };
}

/**
 * Provedor registrado sem adaptador plugado: devolve null, e o checkout recusa com
 * "product_checkout_provider_unavailable". Nunca cai em outro provedor.
 */
const unpluggedChargeOpener: ChargeProviderOpener = () => null;

/**
 * Registro único de provedores: a rota escolhe a entrada, e ninguém mais olha o gateway.
 *
 * O C6 segue sem opener, mesmo com a conexão em GATEWAY_CONNECTIONS: falta o transporte mTLS (sem
 * ele todo envio falha antes de sair) e faltam `resolvePayer` e `pixKey`, que o C6Provider pede e
 * a rota não entrega. Até lá a cobrança é recusada aqui.
 */
export const CHARGE_PROVIDERS: ChargeProviderRegistry = {
  asaas: async ({ service, accountKey }) => {
    const token = await accountKey();
    return token ? asaasSubscriptionChargeProvider(token, service) : null;
  },
  paglog: GATEWAY_CONNECTIONS.paglog
    ? paglogChargeOpener(GATEWAY_CONNECTIONS.paglog)
    : paymentProviderOpener,
  stark: GATEWAY_CONNECTIONS.stark
    ? starkChargeOpener(GATEWAY_CONNECTIONS.stark)
    : unpluggedChargeOpener,
  c6: unpluggedChargeOpener,
};

/**
 * Abre o provedor da rota; null quando o provedor não está no registro ou a conta não está pronta.
 * Com frozenSubscriptionKey só reconcilia, lê e cancela: cobrar de novo é recusado aqui.
 */
export async function openSubscriptionChargeProvider(
  service: RpcClient,
  route: ChargeRoute,
  environment: BillingEnvironment,
  frozenSubscriptionKey: string | null = null,
  registry: ChargeProviderRegistry = CHARGE_PROVIDERS,
): Promise<SubscriptionChargeProvider | null> {
  if (route.environment !== environment || !Object.hasOwn(registry, route.gateway)) return null;
  const provider = await registry[route.gateway]({
    service,
    route,
    accountKey: () => routeToken(service, route, frozenSubscriptionKey),
  });
  if (!provider || !frozenSubscriptionKey) return provider;
  return {
    ...provider,
    issue: () => Promise.reject(new Error("subscription_route_frozen_cannot_issue")),
  };
}
