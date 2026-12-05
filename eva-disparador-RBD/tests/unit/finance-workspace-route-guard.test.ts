import { describe, expect, it } from "vitest";
import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import {
  canAccessFinanceWorkspaceRoute,
  findFinanceWorkspaceRoute,
  getFinanceWorkspaceRoute,
} from "@/lib/eva/v11/finance-workspace";
import type { EvaV11RuntimeContext } from "@/lib/eva/v11/runtime";

function runtime(
  capabilities: string[],
  featureFlags: Record<string, boolean>,
): EvaV11RuntimeContext {
  return {
    userId: "user",
    empresaId: "empresa",
    roles: [],
    positionKeys: [],
    capabilities,
    businessUnitIds: [],
    primaryBusinessUnitId: null,
    featureFlags,
  };
}

describe("finance workspace route registry", () => {
  it("maps every existing operation deep link to the same finance access pair", () => {
    for (const path of [
      "/financeiro/operacao",
      "/financeiro/operacao/contratos",
      "/financeiro/operacao/receber",
      "/financeiro/operacao/pagar",
      "/financeiro/operacao/aprovacoes",
    ]) {
      expect(findFinanceWorkspaceRoute(path)?.key).toBe("finance.operation");
    }
  });

  it("requires both the feature flag and capability before rendering a deep link", () => {
    expect(
      canAccessFinanceWorkspaceRoute(
        runtime(["finance.management.read"], { "eva.finance_management": false }),
        "finance.operation",
      ),
    ).toBe(false);
    expect(
      canAccessFinanceWorkspaceRoute(
        runtime([], { "eva.finance_management": true }),
        "finance.operation",
      ),
    ).toBe(false);
    expect(
      canAccessFinanceWorkspaceRoute(
        runtime(["finance.management.read"], { "eva.finance_management": true }),
        "finance.operation",
      ),
    ).toBe(true);
  });

  it("keeps people and franchise financial areas isolated from management", () => {
    const management = runtime(["finance.management.read"], {
      "eva.finance_management": true,
    });

    expect(canAccessFinanceWorkspaceRoute(management, "finance.people")).toBe(false);
    expect(canAccessFinanceWorkspaceRoute(management, "franchise.finance")).toBe(false);
  });

  it("guards the finance close route with finance management access", () => {
    expect(findFinanceWorkspaceRoute("/financeiro/fechamento")?.key).toBe("finance.close");
    expect(
      canAccessFinanceWorkspaceRoute(
        runtime(["finance.management.read"], { "eva.finance_management": false }),
        "finance.close",
      ),
    ).toBe(false);
    expect(
      canAccessFinanceWorkspaceRoute(
        runtime(["finance.management.read"], { "eva.finance_management": true }),
        "finance.close",
      ),
    ).toBe(true);
  });

  it("renders the finance close page through the capability and flag guard", async () => {
    const routes = await readFile(
      resolve(process.cwd(), "src/lib/eva/v11/planned-routes.tsx"),
      "utf8",
    );
    expect(routes).toContain(
      'financeWorkspaceElement("finance.close", <FinanceMonthCloseControlV11Page />)',
    );
  });

  it("preserves each specialized route's existing capability and flag", () => {
    expect(getFinanceWorkspaceRoute("finance.dre")).toMatchObject({
      capability: "finance.dre.read",
      flag: "eva.finance_dre",
    });
    expect(getFinanceWorkspaceRoute("finance.cash")).toMatchObject({
      capability: "finance.cash.read",
      flag: "eva.finance_cash",
    });
  });
});
