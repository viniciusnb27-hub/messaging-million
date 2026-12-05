import type { BankingConnection } from "./banking-provider.ts";
import {
  C6Client,
  c6BaseUrlFromEnv,
  C6ConfigError,
  type C6Credentials,
  type C6Transport,
} from "./c6-client.ts";
import type { BankRpcClient } from "./paglog-connection.ts";

// Abre a conexão do C6 de uma empresa: conta de cobrança ativa, base por C6_BASE_URL e segredo lido
// do Vault na hora do uso. O segredo é um JSON { clientId, clientSecret, certificate, privateKey }.
// O transporte mTLS é injetado por quem chama; sem ele, qualquer envio falha antes de sair.
// Nenhuma mensagem de erro leva credencial ou certificado.

const PROVIDER_CODE = "c6";

export interface C6ConnectionInput {
  empresaId: string;
  environment: BankingConnection["environment"];
  billingAccountId?: string;
  allowSuspended?: boolean;
  transport?: C6Transport;
  /** Leitura de variável de ambiente; no Deno é `(name) => Deno.env.get(name)`. */
  readEnv: (name: string) => string | undefined;
}

export interface C6Connection {
  client: C6Client;
  accountRef: string;
  connection: BankingConnection;
}

interface BillingAccountRef {
  billingAccountId: string;
  accountRef: string;
  credentialSecretName: string;
}

const isObject = (value: unknown): value is Record<string, unknown> =>
  typeof value === "object" && value !== null && !Array.isArray(value);
const objectAt = (value: unknown) => (isObject(value) ? value : undefined);
const textAt = (value: unknown) => (typeof value === "string" && value !== "" ? value : undefined);

async function resolveAccount(
  service: BankRpcClient,
  { empresaId, environment, billingAccountId: wanted, allowSuspended }: C6ConnectionInput,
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
    throw new C6ConfigError("Empresa sem conta de cobrança ativa no C6 neste ambiente.");
  }
  return { billingAccountId, accountRef, credentialSecretName };
}

function parseCredentials(secret: unknown): C6Credentials {
  let parsed: unknown;
  try {
    parsed = typeof secret === "string" ? JSON.parse(secret) : undefined;
  } catch {
    parsed = undefined;
  }
  const fields = objectAt(parsed);
  const clientId = textAt(fields?.clientId);
  const clientSecret = textAt(fields?.clientSecret);
  const certificate = textAt(fields?.certificate);
  const privateKey = textAt(fields?.privateKey);
  if (!clientId || !clientSecret || !certificate || !privateKey) {
    throw new C6ConfigError("Segredo do C6 fora do formato esperado.");
  }
  return { clientId, clientSecret, certificate, privateKey };
}

async function readCredentials(
  service: BankRpcClient,
  account: BillingAccountRef,
  { empresaId, environment, allowSuspended }: C6ConnectionInput,
): Promise<C6Credentials> {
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
    throw new C6ConfigError("Credencial do C6 indisponível para esta conta.");
  }
  return parseCredentials(runtime.apiKey);
}

export async function openC6Connection(
  service: BankRpcClient,
  input: C6ConnectionInput,
): Promise<C6Connection> {
  const { empresaId, environment } = input;
  const baseUrl = c6BaseUrlFromEnv(input.readEnv);
  const account = await resolveAccount(service, input);
  return {
    client: new C6Client({
      baseUrl,
      credentials: () => readCredentials(service, account, input),
      ...(input.transport ? { transport: input.transport } : {}),
    }),
    accountRef: account.accountRef,
    connection: {
      empresaId,
      providerCode: PROVIDER_CODE,
      environment,
      credentialSecretName: account.credentialSecretName,
    },
  };
}
