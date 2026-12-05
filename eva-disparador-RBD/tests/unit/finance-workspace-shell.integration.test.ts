import { isValidElement, type ReactNode } from "react";
import { describe, expect, it } from "vitest";
import { FinanceWorkspaceShell } from "@/components/eva/FinanceWorkspaceShell";
import { isHiddenWorkspaceHref } from "@/lib/eva/v11/hidden-workspaces";
import {
  EVA_V11_FINANCE_OPERATION_ROUTES,
  EVA_V11_PLANNED_ROUTES,
} from "@/lib/eva/v11/planned-routes";

function countShells(node: ReactNode): number {
  if (!isValidElement(node)) return 0;

  const self = node.type === FinanceWorkspaceShell ? 1 : 0;
  const children = node.props.children as ReactNode | undefined;
  return (
    self +
    (Array.isArray(children)
      ? children.reduce((total, child) => total + countShells(child), 0)
      : countShells(children))
  );
}

describe("finance workspace shell integration", () => {
  it("wraps every planned /financeiro route exactly once", () => {
    // Telas escondidas pelo dono (26/10) redirecionam e não têm shell.
    const plannedFinance = EVA_V11_PLANNED_ROUTES.filter(
      (route) => route.path.startsWith("/financeiro") && !isHiddenWorkspaceHref(route.path),
    );

    expect(plannedFinance.length).toBeGreaterThan(0);
    for (const route of plannedFinance) {
      expect(countShells(route.element)).toBe(1);
    }
  });

  it("wraps every finance operation deep link exactly once", () => {
    for (const route of EVA_V11_FINANCE_OPERATION_ROUTES) {
      expect(route.path).toMatch(/^\/financeiro/);
      expect(countShells(route.element)).toBe(1);
    }
  });

  it("keeps the shell transparent to the current deep-link search context", () => {
    const shell = FinanceWorkspaceShell.toString();

    expect(shell).not.toMatch(/Navigate|navigate\s*\(|setSearchParams|useNavigate/);
    expect(shell).toContain("children");
  });
});
