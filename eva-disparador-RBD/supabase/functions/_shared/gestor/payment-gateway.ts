// Roteamento de cobrança por parceiro (frente 4).
//
// Cada organização escolhe um provedor de cobrança (gestor.payment_gateway_for).
// Este módulo é o registro dos provedores e a única porta de entrada usada pelo
// portal público, pelo outbox-worker, pelo integration-worker e pelos webhooks:
// resolve o gateway da organização e devolve o adapter (interface em
// payment-gateway-core.ts).
//
// Hoje: ASAAS (conta Asaas da própria organização) e MANUAL (sem gateway
// externo, baixa manual; padrão do SQL).
//
// Provedor novo: um arquivo payment-provider-<codigo>.ts com o adapter, uma
// linha em PAYMENT_PROVIDERS abaixo (é o membro do tipo PaymentGateway) e a
// credencial no Vault como gestor_<codigo>_api_key:<org> (ver
// payment-gateway-core.ts). Nunca credencial de variável de ambiente.

import {
  callGestorFunction,
  asRecord,
  type PaymentProviderAdapter,
  type ProviderContext,
  type ServiceClientLike,
} from "./payment-gateway-core.ts";
import { asaasPaymentProvider } from "./payment-provider-asaas.ts";
import { manualPaymentProvider } from "./payment-provider-manual.ts";

export * from "./payment-gateway-core.ts";

export const PAYMENT_PROVIDERS = {
  ASAAS: asaasPaymentProvider,
  MANUAL: manualPaymentProvider,
} as const satisfies Record<string, PaymentProviderAdapter>;

export type PaymentGateway = keyof typeof PAYMENT_PROVIDERS;

// Sem configuração gravada (ou valor desconhecido): MANUAL, padrão do SQL.
export const DEFAULT_PAYMENT_GATEWAY: PaymentGateway = "MANUAL";

function isPaymentGateway(value: string): value is PaymentGateway {
  return Object.hasOwn(PAYMENT_PROVIDERS, value);
}

export function normalizeGateway(value: unknown): PaymentGateway {
  const code = String(value ?? "").toUpperCase();
  return isPaymentGateway(code) ? code : DEFAULT_PAYMENT_GATEWAY;
}

// Adapter pelo código exato (destino do outbox, provider do inbox ou da
// cobrança); null quando não é um provedor de cobrança.
export function paymentProvider(code: unknown): PaymentProviderAdapter | null {
  const value = String(code ?? "");
  return isPaymentGateway(value) ? PAYMENT_PROVIDERS[value] : null;
}

export interface ResolvedPaymentGateway {
  gateway: PaymentGateway;
  provider: PaymentProviderAdapter;
  // Credencial do Vault no formato do adapter. Nunca vai para log ou resposta.
  credentials: unknown | null;
  // Origem da credencial, para diagnóstico. Nunca o valor.
  credentialSource?: "VAULT";
  // false: provedor externo sem credencial no Vault; o chamador falha fechado.
  ready: boolean;
}

export async function resolvePaymentGateway(
  serviceClient: ServiceClientLike,
  organizationId: string,
): Promise<ResolvedPaymentGateway> {
  const settings = await callGestorFunction(serviceClient, "payment_gateway_for", {
    target_organization_id: organizationId,
  });
  const settingsRecord = asRecord(settings.data);
  const gateway = normalizeGateway(settingsRecord?.gateway);
  const provider: PaymentProviderAdapter = PAYMENT_PROVIDERS[gateway];
  if (!provider.external) return { gateway, provider, credentials: null, ready: true };

  const credentials = await provider.loadCredentials(serviceClient, organizationId, settingsRecord);
  // Sem credencial no Vault: nenhum fallback de ambiente.
  return credentials
    ? { gateway, provider, credentials, credentialSource: "VAULT", ready: true }
    : { gateway, provider, credentials: null, ready: false };
}

export function providerContext(
  resolved: ResolvedPaymentGateway,
  client: ServiceClientLike,
  encryptionKey: string,
): ProviderContext {
  return { client, encryptionKey, credentials: resolved.credentials };
}
