import type { BankingConnection } from "./banking-provider.ts";
import {
  objectAt,
  PaglogClient,
  paglogBaseUrlFromEnv,
  PaglogConfigError,
  type PaglogCredentials,
  textAt,
} from "./paglog-client.ts";

// Abre a conexão da Paglog de uma empresa: conta de cobrança ativa, base por PAGLOG_BASE_URL e
// senha lida do Vault na hora do login. O segredo é um JSON { "email": ..., "password": ... }.
//
// A carteira é o `account_ref` da conta de cobrança: a API só fala pela carteira do login, então a
// conta da credencial e a carteira são a mesma coisa. O token de 30 minutos fica só na memória do
// PaglogClient, que o renova antes de vencer. Nenhuma mensagem de erro leva e-mail, senha ou token.
//
// Quem já conhece a conta de cobrança abre por ela: a conta ativa de hoje pode ser outra. Só leitura
// pede `allowSuspended`: a cobrança viva de conta suspensa continua sendo consultada.

const PROVIDER_CODE = "paglog";

export interface BankRpcClient {
  rpc(
    name: string,
    parameters: Record<string, unknown>,
  ): PromiseLike<{ data: unknown; error: unknown }>;
}

export interface PaglogConnectionInput {
  empresaId: string;
  environment: BankingConnection["environment"];
  billingAccountId?: string;
  allowSuspended?: boolean;
}

export interface PaglogConnection {
  client: PaglogClient;
  walletId: string;
  connection: BankingConnection;
}

interface BillingAccountRef {
  billingAccountId: string;
  accountRef: string;
  credentialSecretName: string;
}

async function resolveAccount(
  service: BankRpcClient,
  { empresaId, environment, billingAccountId: wanted, allowSuspended }: PaglogConnectionInput,
): Promise<BillingAccountRef> {
  const { data, error } = wanted
    ? await service.rpc("eva_bank_connection_resolve_account", {
        p_billing_account_id: wanted,
        p_provider: PROVIDER_CODE,
        p_environment: environment,
        p_allow_suspended: allowSuspended === true,
      })
    : await service.rpc("eva_bank_connection_resolve", {
        p_empresa_id: empresaId,
        p_provider: PROVIDER_CODE,
        p_environment: environment,
      });
  const account = objectAt(data);
  const billingAccountId = textAt(account?.billingAccountId);
  const accountRef = textAt(account?.accountRef);
  const credentialSecretName = textAt(account?.credentialSecretName);
  if (
    error ||
    !billingAccountId ||
    !accountRef ||
    !credentialSecretName ||
    (wanted && account?.empresaId !== empresaId)
  ) {
    throw new PaglogConfigError("Empresa sem conta de cobrança ativa na Paglog neste ambiente.");
  }
  return { billingAccountId, accountRef, credentialSecretName };
}

function parseCredentials(secret: unknown): PaglogCredentials {
  let parsed: unknown;
  try {
    parsed = typeof secret === "string" ? JSON.parse(secret) : undefined;
  } catch {
    parsed = undefined;
  }
  const email = textAt(objectAt(parsed)?.email);
  const password = textAt(objectAt(parsed)?.password);
  if (!email || !password) {
    throw new PaglogConfigError("Segredo da Paglog fora do formato esperado.");
  }
  return { email, password };
}

async function readCredentials(
  service: BankRpcClient,
  account: BillingAccountRef,
  { empresaId, environment, allowSuspended }: PaglogConnectionInput,
): Promise<PaglogCredentials> {
  const { data, error } = await service.rpc(
    allowSuspended ? "eva_billing_account_read_secret" : "eva_billing_account_runtime_secret",
    { p_billing_account_id: account.billingAccountId, p_environment: environment },
  );
  const runtime = objectAt(data);
  if (
    error ||
    runtime?.gateway !== PROVIDER_CODE ||
    runtime.empresaId !== empresaId ||
    runtime.accountRef !== account.accountRef ||
    runtime.environment !== environment
  ) {
    throw new PaglogConfigError("Credencial da Paglog indisponível para esta conta.");
  }
  return parseCredentials(runtime.apiKey);
}

export async function openPaglogConnection(
  service: BankRpcClient,
  input: PaglogConnectionInput,
): Promise<PaglogConnection> {
  const { empresaId, environment } = input;
  const baseUrl = paglogBaseUrlFromEnv((name) => Deno.env.get(name));
  const account = await resolveAccount(service, input);
  return {
    client: new PaglogClient({
      baseUrl,
      credentials: () => readCredentials(service, account, input),
    }),
    walletId: account.accountRef,
    connection: {
      empresaId,
      providerCode: PROVIDER_CODE,
      environment,
      credentialSecretName: account.credentialSecretName,
    },
  };
}
