import {
  type BillingAccountSummary,
  type BillingEnvironment,
  type GatewayCode,
  isGatewayCode,
  resolveEmpresaGateway,
} from "./gateway-routing.ts";

// Camada única de roteamento de recebimento: decide, por cobrança, quem recebe e em qual conta.
// É a única que olha regra, flag e contas; o checkout só usa a rota que sai daqui, e a rota fica
// gravada na cobrança antes do despacho. Uma cobrança já despachada segue a rota gravada para
// sempre (reconciliar, cancelar): trocar a regra só vale para cobrança nova.
//
// A escolha da conta continua em resolveEmpresaGateway. Regras desta camada:
// - flag eva.payment_routing desligada: regra ignorada, recebe a empresa vendedora;
// - flag ligada com regra ativa: recebe a empresa da regra, na conta que a regra aponta;
// - regra que aponta uma conta indisponível recusa; nunca cai na conta padrão;
// - conta padrão só para a dona dela (MobiMedical), como em todo checkout;
// - só conta atendida: a conexão do worker do inbox, ou a conta de provedor que o banco diz estar
//   com a sincronização de cobranças ligada. Em outra o pagamento nunca seria lido.

export type ChargeRouteKind = "default_account" | "billing_account";
export type ChargeRouteReason = "flag_off" | "no_active_account" | "active_account" | "rule";
export type ChargeRouteRefusal =
  | "billing_account_required"
  | "route_account_unavailable"
  | "route_account_unattended"
  | "provider_unavailable";

export interface ChargeRoute {
  kind: ChargeRouteKind;
  reason: ChargeRouteReason;
  receiverEmpresaId: string;
  gateway: GatewayCode;
  environment: BillingEnvironment;
  billingAccountId: string | null;
  accountRef: string;
  ruleId: string | null;
}

export type ChargeRouteAccount = BillingAccountSummary & {
  accountRef: string;
  /** Só o banco diz: a sincronização de cobranças atende esta conta. Asaas nunca vem com true. */
  eventsServed?: boolean;
};

export interface ChargeRouteRule {
  id: string;
  receiverEmpresaId: string;
  billingAccountId: string | null;
}

/** O que o banco devolve em eva_payment_route_inputs. Nunca traz chave nem nome de segredo. */
export interface ChargeRouteSnapshot {
  flagEnabled: boolean;
  rule: ChargeRouteRule | null;
  accounts: readonly ChargeRouteAccount[];
  enabledProviders: readonly string[];
  defaultAccountOwnerEmpresaId: string | null;
}

export interface ChargeRoutingInput extends ChargeRouteSnapshot {
  sellerEmpresaId: string;
  environment: BillingEnvironment;
  /** Conta do provedor por trás da conta padrão (conexão Asaas configurada na Edge). */
  defaultAccountRef(empresaId: string): string | null;
  /** Conexão que o worker do inbox atende; null = nenhuma, e nada é roteado. */
  servedConnection: { empresaId: string; accountRef: string } | null;
}

export type ChargeRouteDecision =
  | { kind: "routed"; route: ChargeRoute }
  | { kind: "refused"; code: ChargeRouteRefusal };

export function resolveChargeRoute(input: ChargeRoutingInput): ChargeRouteDecision {
  const rule = input.flagEnabled ? input.rule : null;
  const receiverEmpresaId = rule?.receiverEmpresaId ?? input.sellerEmpresaId;
  const accounts = rule?.billingAccountId
    ? input.accounts.filter((account) => account.id === rule.billingAccountId)
    : input.accounts;
  const gatewayRoute = resolveEmpresaGateway({
    empresaId: receiverEmpresaId,
    environment: input.environment,
    flagEnabled: input.flagEnabled,
    accounts,
    enabledProviders: input.enabledProviders,
    defaultAccountOwnerEmpresaId: input.defaultAccountOwnerEmpresaId,
  });
  if (rule?.billingAccountId && gatewayRoute.kind !== "billing_account")
    return { kind: "refused", code: "route_account_unavailable" };
  if (gatewayRoute.kind === "billing_account_required")
    return { kind: "refused", code: "billing_account_required" };
  const decided = {
    receiverEmpresaId,
    environment: input.environment,
    ruleId: rule?.id ?? null,
  };
  const served = (route: ChargeRoute): ChargeRouteDecision =>
    (route.receiverEmpresaId === input.servedConnection?.empresaId &&
      route.accountRef === input.servedConnection.accountRef) ||
    accounts.some((item) => item.id === route.billingAccountId && item.eventsServed === true)
      ? { kind: "routed", route }
      : { kind: "refused", code: "route_account_unattended" };
  if (gatewayRoute.kind === "default_account") {
    const accountRef = input.defaultAccountRef(receiverEmpresaId);
    if (!accountRef) return { kind: "refused", code: "provider_unavailable" };
    return served({
      ...decided,
      kind: "default_account",
      reason: rule ? "rule" : gatewayRoute.reason,
      gateway: "asaas",
      billingAccountId: null,
      accountRef,
    });
  }
  const account = accounts.find((item) => item.id === gatewayRoute.billingAccountId);
  if (!account) return { kind: "refused", code: "route_account_unavailable" };
  return served({
    ...decided,
    kind: "billing_account",
    reason: rule ? "rule" : "active_account",
    gateway: gatewayRoute.gateway,
    billingAccountId: account.id,
    accountRef: account.accountRef,
  });
}

export function sameChargeRoute(left: ChargeRoute | null, right: ChargeRoute | null): boolean {
  return (
    left !== null &&
    right !== null &&
    left.receiverEmpresaId === right.receiverEmpresaId &&
    left.gateway === right.gateway &&
    left.environment === right.environment &&
    left.billingAccountId === right.billingAccountId &&
    left.accountRef === right.accountRef
  );
}

type Row = Record<string, unknown>;

const isRow = (value: unknown): value is Row =>
  typeof value === "object" && value !== null && !Array.isArray(value);
const text = (value: unknown): value is string => typeof value === "string" && value.length > 0;
const optionalText = (value: unknown): value is string | null => value === null || text(value);
const environmentOf = (value: unknown): value is BillingEnvironment =>
  value === "sandbox" || value === "production";

/** Resposta de eva_payment_route_inputs; qualquer formato estranho vira null (fail-closed). */
export function parseChargeRouteSnapshot(value: unknown): ChargeRouteSnapshot | null {
  if (!isRow(value) || typeof value.flagEnabled !== "boolean") return null;
  if (!Array.isArray(value.accounts) || !Array.isArray(value.enabledProviders)) return null;
  if (!optionalText(value.defaultAccountOwnerEmpresaId ?? null)) return null;
  const rule = value.rule ?? null;
  if (
    rule !== null &&
    (!isRow(rule) ||
      !text(rule.id) ||
      !text(rule.receiverEmpresaId) ||
      !optionalText(rule.billingAccountId ?? null))
  )
    return null;
  const accounts = value.accounts as unknown[];
  if (
    !accounts.every(
      (account) =>
        isRow(account) &&
        text(account.id) &&
        text(account.empresaId) &&
        text(account.gateway) &&
        text(account.accountRef) &&
        text(account.status) &&
        environmentOf(account.environment),
    )
  )
    return null;
  return {
    flagEnabled: value.flagEnabled,
    rule: rule && {
      id: rule.id as string,
      receiverEmpresaId: rule.receiverEmpresaId as string,
      billingAccountId: (rule.billingAccountId as string | null | undefined) ?? null,
    },
    accounts: accounts as ChargeRouteAccount[],
    enabledProviders: (value.enabledProviders as unknown[]).filter(text),
    defaultAccountOwnerEmpresaId: (value.defaultAccountOwnerEmpresaId as string | null) ?? null,
  };
}

/** Rota gravada na cobrança. `frozen`: já despachada, vale a gravada e nenhuma decisão nova. */
export interface RecordedChargeRoute {
  frozen: boolean;
  route: ChargeRoute | null;
}

export function parseRecordedChargeRoute(value: unknown): RecordedChargeRoute | null {
  if (!isRow(value) || typeof value.frozen !== "boolean") return null;
  const route = value.route ?? null;
  if (route === null) return { frozen: value.frozen, route: null };
  if (
    !isRow(route) ||
    (route.kind !== "default_account" && route.kind !== "billing_account") ||
    !isGatewayCode(route.gateway) ||
    !environmentOf(route.environment) ||
    !text(route.receiverEmpresaId) ||
    !text(route.accountRef) ||
    !text(route.reason) ||
    !optionalText(route.billingAccountId ?? null) ||
    !optionalText(route.ruleId ?? null)
  )
    return null;
  return {
    frozen: value.frozen,
    route: {
      kind: route.kind,
      reason: route.reason as ChargeRouteReason,
      receiverEmpresaId: route.receiverEmpresaId,
      gateway: route.gateway,
      environment: route.environment,
      billingAccountId: (route.billingAccountId as string | null | undefined) ?? null,
      accountRef: route.accountRef,
      ruleId: (route.ruleId as string | null | undefined) ?? null,
    },
  };
}
