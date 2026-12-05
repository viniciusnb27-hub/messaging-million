import { describe, expect, it } from "vitest";
import { FinanceWorkspaceRouteGuard } from "@/components/eva/FinanceWorkspaceRouteGuard";
import { FinanceWorkspaceShell } from "@/components/eva/FinanceWorkspaceShell";
import { V11ModuleRouteGuard } from "@/components/eva/V11ModuleRouteGuard";
import { FinanceCentersV11Page } from "@/lib/eva/v11/planned-route-pages";
import { EVA_V11_PLANNED_ROUTES } from "@/lib/eva/v11/planned-routes";

describe("finance centers route", () => {
  it("uses the dedicated read-only V11 page", () => {
    const route = EVA_V11_PLANNED_ROUTES.find(
      (candidate) => candidate.moduleKey === "finance.centers",
    );

    expect(route?.path).toBe("/financeiro/centros");
    expect(route?.element.type).toBe(V11ModuleRouteGuard);
    const shell = route?.element.props.children;
    expect(shell.type).toBe(FinanceWorkspaceShell);
    const guard = shell.props.children;
    expect(guard.type).toBe(FinanceWorkspaceRouteGuard);
    expect(guard.props.routeKey).toBe("finance.centers");
    expect(guard.props.children.type).toBe(FinanceCentersV11Page);
  });
});
