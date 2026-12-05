import { describe, expect, it } from "vitest";
import {
  assertFinanceHumanTestFixturePlan,
  buildFinanceHumanTestFixturePlan,
  financeHumanTestRouteMatrix,
  FINANCE_HUMAN_TEST_TENANT_SLUG,
} from "@/lib/eva/v11/finance-human-test";

describe("Finance synthetic human-test contract", () => {
  it("defines the five finance routes needed for the C-Level smoke", () => {
    expect(financeHumanTestRouteMatrix.map((route) => route.path)).toEqual([
      "/financeiro/gestao",
      "/financeiro/operacao/contratos",
      "/financeiro/operacao/receber",
      "/financeiro/operacao/pagar",
      "/financeiro/operacao/aprovacoes",
    ]);
  });

  it("keeps synthetic setup isolated, reset-safe, provider-free and reviewer-separated", () => {
    const plan = buildFinanceHumanTestFixturePlan("synthetic-requester", "synthetic-approver");

    expect(plan).toMatchObject({
      tenantSlug: FINANCE_HUMAN_TEST_TENANT_SLUG,
      contractCount: 1,
      installmentCount: 2,
      pendingExpenseCount: 1,
      externalEffectsAllowed: false,
      providerCallsAllowed: false,
      resetScope: "synthetic_tenant_only",
    });
    expect(() => assertFinanceHumanTestFixturePlan(plan)).not.toThrow();
  });

  it("rejects a single user acting as both requester and approver", () => {
    expect(() => buildFinanceHumanTestFixturePlan("same-user", "same-user")).toThrow(
      "finance_human_test_requires_distinct_requester_and_approver",
    );
  });
});
