export const FINANCE_HUMAN_TEST_TENANT_SLUG = "eva-finance-human-test";
export const FINANCE_HUMAN_TEST_MARKER = "synthetic_finance_human_test_v1";

export const financeHumanTestRouteMatrix = [
  { path: "/financeiro/gestao", role: "c_level", expectation: "readable_management_summary" },
  { path: "/financeiro/operacao/contratos", role: "c_level", expectation: "one_contract" },
  { path: "/financeiro/operacao/receber", role: "c_level", expectation: "two_installments" },
  { path: "/financeiro/operacao/pagar", role: "c_level", expectation: "one_pending_expense" },
  { path: "/financeiro/operacao/aprovacoes", role: "c_level", expectation: "one_pending_approval" },
] as const;

export type FinanceHumanTestFixturePlan = {
  tenantSlug: typeof FINANCE_HUMAN_TEST_TENANT_SLUG;
  marker: typeof FINANCE_HUMAN_TEST_MARKER;
  requesterId: string;
  approverId: string;
  contractCount: 1;
  installmentCount: 2;
  pendingExpenseCount: 1;
  externalEffectsAllowed: false;
  providerCallsAllowed: false;
  resetScope: "synthetic_tenant_only";
};

export function buildFinanceHumanTestFixturePlan(
  requesterId: string,
  approverId: string,
): FinanceHumanTestFixturePlan {
  if (!requesterId || !approverId || requesterId === approverId) {
    throw new Error("finance_human_test_requires_distinct_requester_and_approver");
  }

  return {
    tenantSlug: FINANCE_HUMAN_TEST_TENANT_SLUG,
    marker: FINANCE_HUMAN_TEST_MARKER,
    requesterId,
    approverId,
    contractCount: 1,
    installmentCount: 2,
    pendingExpenseCount: 1,
    externalEffectsAllowed: false,
    providerCallsAllowed: false,
    resetScope: "synthetic_tenant_only",
  };
}

export function assertFinanceHumanTestFixturePlan(plan: FinanceHumanTestFixturePlan): void {
  if (
    plan.tenantSlug !== FINANCE_HUMAN_TEST_TENANT_SLUG ||
    plan.marker !== FINANCE_HUMAN_TEST_MARKER ||
    plan.requesterId === plan.approverId ||
    plan.contractCount !== 1 ||
    plan.installmentCount !== 2 ||
    plan.pendingExpenseCount !== 1 ||
    plan.externalEffectsAllowed ||
    plan.providerCallsAllowed ||
    plan.resetScope !== "synthetic_tenant_only"
  ) {
    throw new Error("invalid_finance_human_test_fixture_plan");
  }
}
