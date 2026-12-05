import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";
import { FINANCIAL_SCOPE_OPTIONS } from "@/lib/eva/financial-intelligence";

describe("Finance Maximum Completeness contract", () => {
  it("keeps the four governed corporate scopes selectable", () => {
    expect(FINANCIAL_SCOPE_OPTIONS).toEqual([
      { key: "consolidated", label: "Yatta consolidado", productKey: null },
      { key: "mobimedical", label: "MobiMedical", productKey: "mobimedical" },
      { key: "freemobi", label: "FreeMobi", productKey: "freemobi" },
      { key: "cardapio-digital", label: "MobiPedidos", productKey: "cardapio-digital" },
    ]);
  });

  it("exposes accounting only through the guarded Finance workspace", async () => {
    const routes = await readFile(
      resolve(process.cwd(), "src/lib/eva/v11/planned-routes.tsx"),
      "utf8",
    );
    const accounting = await readFile(
      resolve(process.cwd(), "src/pages/v11/OperatingDomainPages.tsx"),
      "utf8",
    );

    expect(routes).toContain('moduleKey: "finance.accounting"');
    expect(routes).toContain('path: "/financeiro/contabilidade"');
    expect(routes).toContain("element: financeShell(<AccountingBridgeV11Page />)");
    expect(accounting).toContain('workspace: "finance.accounting"');
    expect(accounting).toContain('createCommandType: "finance.accounting-bridge.upsert"');
  });
});
