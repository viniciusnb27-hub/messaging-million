import {
  hasEvaV11Capability,
  hasEvaV11Flag,
  type EvaV11RuntimeContext,
} from "@/lib/eva/v11/runtime";

export type FinanceWorkspaceRouteKey =
  | "finance.management"
  | "finance.balance"
  | "finance.people"
  | "finance.control"
  | "finance.dre"
  | "finance.nfse"
  | "finance.centers"
  | "finance.units"
  | "finance.debts"
  | "finance.cash"
  | "finance.budget"
  | "finance.close"
  | "finance.planning"
  | "finance.operation"
  | "franchise.finance";

type FinanceWorkspaceRoute = {
  key: FinanceWorkspaceRouteKey;
  paths: readonly string[];
  capability: string;
  flag: string;
};

/**
 * The reporting capability is intentionally separate from the historical
 * Finance V11 `*.read` capabilities, some of which also gate commands.
 * It is a client-side visibility mirror only; RLS/RPC remain authoritative.
 */
export const FINANCE_REPORTING_READ_CAPABILITY = "finance.reporting.read";

export function hasFinanceWorkspaceReadAccess(
  context: EvaV11RuntimeContext | null | undefined,
  capability: string,
) {
  return (
    hasEvaV11Capability(context, capability) ||
    hasEvaV11Capability(context, FINANCE_REPORTING_READ_CAPABILITY)
  );
}

/**
 * Client-side route guard registry for the existing financial workspace.
 *
 * It intentionally mirrors the server-authorized V11 capability/flag model;
 * it does not grant access or replace RLS/RPC authorization.
 */
export const EVA_FINANCE_WORKSPACE_ROUTES: readonly FinanceWorkspaceRoute[] = [
  {
    key: "finance.management",
    paths: ["/financeiro/gestao"],
    capability: "finance.management.read",
    flag: "eva.finance_management",
  },
  {
    key: "finance.balance",
    paths: ["/financeiro/saldos"],
    capability: "finance.management.read",
    flag: "eva.finance_management",
  },
  {
    key: "finance.people",
    paths: ["/financeiro/pessoas"],
    capability: "sales.workspace.read",
    flag: "eva.seller_workspace",
  },
  {
    key: "finance.control",
    paths: ["/financeiro/controle"],
    capability: "finance.management.read",
    flag: "eva.finance_management",
  },
  {
    key: "finance.dre",
    paths: ["/financeiro/dre"],
    capability: "finance.dre.read",
    flag: "eva.finance_dre",
  },
  {
    key: "finance.nfse",
    paths: ["/financeiro/notas-fiscais"],
    capability: "finance.management.read",
    flag: "eva.finance_management",
  },
  {
    key: "finance.centers",
    paths: ["/financeiro/centros"],
    capability: "finance.centers.read",
    flag: "eva.finance_centers",
  },
  {
    key: "finance.units",
    paths: ["/financeiro/unidades"],
    capability: "finance.units.read",
    flag: "eva.finance_units",
  },
  {
    key: "finance.debts",
    paths: ["/financeiro/dividas"],
    capability: "finance.debt.read",
    flag: "eva.finance_debt",
  },
  {
    key: "finance.cash",
    paths: ["/financeiro/fluxo-caixa"],
    capability: "finance.cash.read",
    flag: "eva.finance_cash",
  },
  {
    key: "finance.budget",
    paths: ["/financeiro/orcamento"],
    capability: "finance.budget.read",
    flag: "eva.finance_budget",
  },
  {
    key: "finance.planning",
    paths: ["/financeiro/planejamento"],
    capability: "finance.planning.read",
    flag: "eva.finance_planning",
  },
  {
    key: "finance.close",
    paths: ["/financeiro/fechamento"],
    capability: "finance.management.read",
    flag: "eva.finance_management",
  },
  {
    key: "finance.operation",
    paths: [
      "/financeiro/operacao",
      "/financeiro/operacao/contratos",
      "/financeiro/operacao/receber",
      "/financeiro/operacao/pagar",
      "/financeiro/operacao/aprovacoes",
    ],
    capability: "finance.management.read",
    flag: "eva.finance_management",
  },
  {
    key: "franchise.finance",
    paths: ["/franquia/financeiro"],
    capability: "franchise.finance.own.read",
    flag: "eva.franchise_finance",
  },
];

export function getFinanceWorkspaceRoute(key: FinanceWorkspaceRouteKey) {
  return EVA_FINANCE_WORKSPACE_ROUTES.find((route) => route.key === key) ?? null;
}

export function findFinanceWorkspaceRoute(pathname: string) {
  return (
    EVA_FINANCE_WORKSPACE_ROUTES.find((route) =>
      route.paths.some((path) => pathname === path || pathname.startsWith(`${path}/`)),
    ) ?? null
  );
}

export function canAccessFinanceWorkspaceRoute(
  context: EvaV11RuntimeContext | null | undefined,
  key: FinanceWorkspaceRouteKey,
) {
  const route = getFinanceWorkspaceRoute(key);
  return Boolean(
    route &&
    hasEvaV11Flag(context, route.flag) &&
    hasFinanceWorkspaceReadAccess(context, route.capability),
  );
}
