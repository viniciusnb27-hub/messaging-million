import { type BankingConnection, BankingInvalidRequestError } from "./banking-provider.ts";
import { type C6Connection, openC6Connection } from "./c6-connection.ts";
import { type BillingEnvironment, paymentProviderFor } from "./gateway-routing.ts";
import type { PaglogClient } from "./paglog-client.ts";
import { openPaglogConnection } from "./paglog-connection.ts";
import type { PaymentProvider } from "./payment-provider.ts";
import { openStarkConnection, type StarkConnection } from "./stark-connection.ts";

// Conexão real de cada provedor com cliente próprio. Sem linha aqui, o provedor fica bloqueado:
// nenhuma chamada sai, o checkout segue como antes e o worker de sincronização não faz nada.
//
// É o único ponto de ligação: quem entrega a conexão acrescenta aqui uma linha, e o checkout e o
// worker passam a usar o provedor real, ainda atrás de eva_billing_providers.enabled e das flags.

export type GatewayConnectionService = {
  rpc: (
    fn: string,
    args?: Record<string, unknown>,
  ) => PromiseLike<{ data: unknown; error: unknown }>;
};

export interface PaglogConnection {
  client: PaglogClient;
  walletId: string;
  connection: BankingConnection;
}

/** Escopo comum de abertura de conexão: todo provedor abre presa à empresa, ao ambiente e à conta. */
export type GatewayConnectionScope = {
  empresaId: string;
  environment: BillingEnvironment;
  billingAccountId?: string;
  allowSuspended?: boolean;
};

export type GatewayConnectionOpener<TConnection> = (
  service: GatewayConnectionService,
  scope: GatewayConnectionScope,
) => Promise<TConnection>;

export type PaglogConnectionOpener = GatewayConnectionOpener<PaglogConnection>;

export type StarkConnectionOpener = GatewayConnectionOpener<StarkConnection>;
export type C6ConnectionOpener = GatewayConnectionOpener<C6Connection>;

export type GatewayConnections = {
  paglog?: PaglogConnectionOpener;
  stark?: StarkConnectionOpener;
  c6?: C6ConnectionOpener;
};

export const GATEWAY_CONNECTIONS: GatewayConnections = {
  paglog: openPaglogConnection,
  stark: openStarkConnection,
  // Abre sem transporte mTLS: a conexão existe, mas todo envio falha antes de sair.
  c6: (service, scope) =>
    openC6Connection(service, { ...scope, readEnv: (name) => Deno.env.get(name) }),
};

const noTaxId = () => Promise.reject(new BankingInvalidRequestError("Leitura não usa documento."));

/**
 * Provedor preso à conta: fora dela não há carteira. Falha ao abrir ou conexão de outra empresa,
 * ambiente, provedor ou carteira viram null, sem detalhe: o erro da conexão pode citar a credencial.
 * Com billingAccountId, abre aquela conta, e não a ativa do momento; allowSuspended é só para leitura.
 */
export async function openPaglogProvider(
  open: PaglogConnectionOpener,
  service: GatewayConnectionService,
  scope: {
    empresaId: string;
    environment: BillingEnvironment;
    accountRef: string;
    billingAccountId?: string | null;
    allowSuspended?: boolean;
  },
  resolveTaxId: (token: string) => Promise<string> = noTaxId,
): Promise<PaymentProvider | null> {
  let opened: PaglogConnection;
  try {
    opened = await open(service, {
      empresaId: scope.empresaId,
      environment: scope.environment,
      ...(scope.billingAccountId ? { billingAccountId: scope.billingAccountId } : {}),
      ...(scope.allowSuspended ? { allowSuspended: true } : {}),
    });
  } catch {
    return null;
  }
  const { client, walletId, connection } = opened;
  if (
    !walletId ||
    walletId !== scope.accountRef ||
    connection.empresaId !== scope.empresaId ||
    connection.environment !== scope.environment ||
    connection.providerCode !== "paglog"
  )
    return null;
  return paymentProviderFor("paglog", {
    client,
    resolveTaxId,
    resolveRecipientWallet: async (recipientCode) => {
      if (recipientCode !== scope.accountRef)
        throw new BankingInvalidRequestError("Recebedor fora da conta da rota.");
      return walletId;
    },
  });
}

/**
 * O mesmo, para a Stark: o `account_ref` da rota é o workspace da credencial. Sem
 * resolvePayerAddress o boleto fica bloqueado no provedor e só o Pix cobra: a EVA não guarda o
 * endereço do pagador, e endereço inventado iria para o boleto registrado.
 */
export async function openStarkProvider(
  open: StarkConnectionOpener,
  service: GatewayConnectionService,
  scope: {
    empresaId: string;
    environment: BillingEnvironment;
    accountRef: string;
    billingAccountId?: string | null;
    allowSuspended?: boolean;
  },
  resolveTaxId: (token: string) => Promise<string> = noTaxId,
): Promise<PaymentProvider | null> {
  let opened: StarkConnection;
  try {
    opened = await open(service, {
      empresaId: scope.empresaId,
      environment: scope.environment,
      ...(scope.billingAccountId ? { billingAccountId: scope.billingAccountId } : {}),
      ...(scope.allowSuspended ? { allowSuspended: true } : {}),
    });
  } catch {
    return null;
  }
  const { client, workspaceId, connection } = opened;
  if (
    !workspaceId ||
    workspaceId !== scope.accountRef ||
    connection.empresaId !== scope.empresaId ||
    connection.environment !== scope.environment ||
    connection.providerCode !== "stark"
  )
    return null;
  return paymentProviderFor("stark", { client, workspaceId, resolveTaxId });
}
