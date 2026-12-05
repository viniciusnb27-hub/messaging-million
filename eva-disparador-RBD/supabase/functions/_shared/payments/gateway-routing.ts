import { PaglogProvider, type PaglogProviderDeps } from "./paglog-provider.ts";
import type { PaymentProvider } from "./payment-provider.ts";
import { StarkProvider, type StarkProviderDeps } from "./stark-provider.ts";

// Roteamento explícito do gateway por empresa (B1). Dona da conta Asaas PADRÃO: a MOBIMEDICAL
// (CNPJ 67.043.320/0001-08; segredo eva_asaas_api_key / secret "production"), não a EVA/Yatta.
// Regra única:
// - conta de cobrança ativa própria da empresa (private.eva_billing_accounts, flag
//   eva.gateway_por_empresa ligada) => essa conta. Paglog só sai daqui se o provedor estiver
//   habilitado, e sem conexão aberta o adapter bloqueia toda chamada real;
// - sem conta própria ativa: só a MobiMedical (dona da conta padrão) usa a conta padrão, como hoje;
//   qualquer outra empresa (Cruzeiro, Celomar, EVA/Yatta, futuras) => "billing_account_required":
//   o checkout recusa, para o dinheiro de uma empresa nunca cair na carteira de outra.
// Conta de outro ambiente, suspensa, rascunho ou de provedor desligado nunca vence.

// Provedor novo entra aqui e em CHARGE_PROVIDERS (subscription-charge-provider.ts); o checkout não
// muda. Estar na lista não liga nada: quem liga é eva_billing_providers.enabled e a conta ativa.
// "c6" está registrado, mas não cobra: o motivo está em CHARGE_PROVIDERS.
export const GATEWAY_CODES = ["asaas", "paglog", "stark", "c6"] as const;
export type GatewayCode = (typeof GATEWAY_CODES)[number];

export const isGatewayCode = (value: unknown): value is GatewayCode =>
  (GATEWAY_CODES as readonly unknown[]).includes(value);

export type BillingEnvironment = "sandbox" | "production";

export interface BillingAccountSummary {
  id: string;
  empresaId: string;
  gateway: string;
  environment: BillingEnvironment;
  status: "draft" | "active" | "suspended" | "closed";
}

export interface GatewayRoutingInput {
  empresaId: string;
  environment: BillingEnvironment;
  flagEnabled: boolean;
  accounts: readonly BillingAccountSummary[];
  enabledProviders: readonly string[];
  /** Empresa dona da conta padrão (MobiMedical), de eva_billing_default_account_allowed. */
  defaultAccountOwnerEmpresaId: string | null;
}

export type GatewayRoute =
  | { kind: "default_account"; reason: "flag_off" | "no_active_account" }
  | { kind: "billing_account_required" }
  | { kind: "billing_account"; gateway: GatewayCode; billingAccountId: string };

export function resolveEmpresaGateway(input: GatewayRoutingInput): GatewayRoute {
  const isDefaultOwner =
    input.defaultAccountOwnerEmpresaId !== null &&
    input.empresaId === input.defaultAccountOwnerEmpresaId;
  const fallback = (reason: "flag_off" | "no_active_account"): GatewayRoute =>
    isDefaultOwner ? { kind: "default_account", reason } : { kind: "billing_account_required" };
  if (!input.flagEnabled) return fallback("flag_off");
  const account = input.accounts.find(
    (item) =>
      item.empresaId === input.empresaId &&
      item.environment === input.environment &&
      item.status === "active" &&
      isGatewayCode(item.gateway) &&
      input.enabledProviders.includes(item.gateway),
  );
  if (!account) return fallback("no_active_account");
  return {
    kind: "billing_account",
    gateway: account.gateway as GatewayCode,
    billingAccountId: account.id,
  };
}

type ProviderConnections = { paglog: PaglogProviderDeps; stark: StarkProviderDeps };

// Provedor sem linha aqui (c6): paymentProviderFor devolve null e a cobrança é recusada, sem cair em
// outro provedor.
const PAYMENT_PROVIDERS: {
  [Gateway in keyof ProviderConnections]: (
    connection?: ProviderConnections[Gateway],
  ) => PaymentProvider;
} = {
  paglog: (connection) => new PaglogProvider(connection),
  stark: (connection) => new StarkProvider(connection),
};

/**
 * Adapter do provedor pela interface PaymentProvider. Asaas devolve null de propósito: o Asaas
 * continua no código atual (asaas-*.ts) e não é refatorado nesta fase. Sem `connection` o adapter
 * fica bloqueado: nenhuma chamada real sai dele.
 */
export function paymentProviderFor<Gateway extends keyof ProviderConnections>(
  gateway: Gateway,
  connection?: ProviderConnections[Gateway],
): PaymentProvider;
export function paymentProviderFor(gateway: GatewayCode): PaymentProvider | null;
export function paymentProviderFor(
  gateway: GatewayCode,
  connection?: PaglogProviderDeps & StarkProviderDeps,
): PaymentProvider | null {
  if (gateway !== "paglog" && gateway !== "stark") return null;
  return PAYMENT_PROVIDERS[gateway](connection);
}
