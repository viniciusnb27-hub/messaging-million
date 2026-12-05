import type { BankingConnection } from "./banking-provider.ts";
import { objectAt, textAt } from "./paglog-client.ts";
import type { BankRpcClient } from "./paglog-connection.ts";
import { StarkClient, StarkConfigError, type StarkCredentials } from "./stark-client.ts";

// Abre a conexão da Stark de uma empresa: conta de cobrança ativa, base pelo ambiente e chave privada
// lida do Vault no primeiro pedido. O segredo é um JSON { "accessId": ..., "privateKey": ... }, com
// `accessId` no formato da doc: "project/<id>" ou "organization/<id>/workspace/<id>".
//
// O `account_ref` da conta de cobrança é o id do workspace, a conta bancária da Stark: a credencial
// fala por um workspace só. Nenhuma mensagem de erro leva Access-Id, chave ou assinatura.
//
// Quem já conhece a conta de cobrança abre por ela: a conta ativa de hoje pode ser outra. Só leitura
// pede `allowSuspended`: a cobrança viva de conta suspensa continua sendo consultada.

const PROVIDER_CODE = "stark";

export interface StarkConnectionInput {
  empresaId: string;
  environment: BankingConnection["environment"];
  billingAccountId?: string;
  allowSuspended?: boolean;
}

export interface StarkConnection {
  client: StarkClient;
  workspaceId: string;
  connection: BankingConnection;
}

interface BillingAccountRef {
  billingAccountId: string;
  accountRef: string;
  credentialSecretName: string;
}

async function resolveAccount(
  service: BankRpcClient,
  { empresaId, environment, billingAccountId: wanted, allowSuspended }: StarkConnectionInput,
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
    throw new StarkConfigError("Empresa sem conta de cobrança ativa na Stark neste ambiente.");
  }
  return { billingAccountId, accountRef, credentialSecretName };
}

function parseCredentials(secret: unknown): StarkCredentials {
  let parsed: unknown;
  try {
    parsed = typeof secret === "string" ? JSON.parse(secret) : undefined;
  } catch {
    parsed = undefined;
  }
  const accessId = textAt(objectAt(parsed)?.accessId);
  const privateKey = textAt(objectAt(parsed)?.privateKey);
  if (!accessId || !privateKey) {
    throw new StarkConfigError("Segredo da Stark fora do formato esperado.");
  }
  return { accessId, privateKey };
}

async function readCredentials(
  service: BankRpcClient,
  account: BillingAccountRef,
  { empresaId, environment, allowSuspended }: StarkConnectionInput,
): Promise<StarkCredentials> {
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
    throw new StarkConfigError("Credencial da Stark indisponível para esta conta.");
  }
  return parseCredentials(runtime.apiKey);
}

export async function openStarkConnection(
  service: BankRpcClient,
  input: StarkConnectionInput,
): Promise<StarkConnection> {
  const { empresaId, environment } = input;
  const account = await resolveAccount(service, input);
  return {
    client: new StarkClient({
      environment,
      credentials: () => readCredentials(service, account, input),
    }),
    workspaceId: account.accountRef,
    connection: {
      empresaId,
      providerCode: PROVIDER_CODE,
      environment,
      credentialSecretName: account.credentialSecretName,
    },
  };
}
