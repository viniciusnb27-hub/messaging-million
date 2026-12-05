import { describe, expect, it } from "vitest";
import { FinanceWorkspaceRouteGuard } from "@/components/eva/FinanceWorkspaceRouteGuard";
import { FinanceWorkspaceShell } from "@/components/eva/FinanceWorkspaceShell";
import { V11ModuleRouteGuard } from "@/components/eva/V11ModuleRouteGuard";
import { EVA_V11_PLANNED_ROUTES } from "@/lib/eva/v11/planned-routes";
import { HIDDEN_PLACEHOLDER_WORKSPACES } from "@/lib/eva/v11/hidden-workspaces";
import { FinanceBudgetV11Page } from "@/lib/eva/v11/planned-route-pages";
import { FinanceDebtsV11Page } from "@/lib/eva/v11/planned-route-pages";
import { FinanceUnitsV11Page } from "@/lib/eva/v11/planned-route-pages";

const expectedPages = {
  "finance.units": FinanceUnitsV11Page,
  "finance.debts": FinanceDebtsV11Page,
  "finance.budget": FinanceBudgetV11Page,
} as const;

describe("finance workspace specialized read-only pages", () => {
  it("replaces each generic auto module and preserves its route guard", () => {
    for (const [moduleKey, page] of Object.entries(expectedPages)) {
      const route = EVA_V11_PLANNED_ROUTES.find((candidate) => candidate.moduleKey === moduleKey);
      // Orçamento e Dívidas foram escondidas pelo dono (26/10): a rota redireciona.
      if (route && HIDDEN_PLACEHOLDER_WORKSPACES[route.path]) {
        expect(route.element.props.to).toBe(HIDDEN_PLACEHOLDER_WORKSPACES[route.path]);
        continue;
      }

      expect(route?.element.type).toBe(V11ModuleRouteGuard);
      const shell = route?.element.props.children;
      expect(shell.type).toBe(FinanceWorkspaceShell);
      const guard = shell.props.children;
      expect(guard.type).toBe(FinanceWorkspaceRouteGuard);
      expect(guard.props.routeKey).toBe(moduleKey);
      expect(guard.props.children.type).toBe(page);
    }
  });
});
