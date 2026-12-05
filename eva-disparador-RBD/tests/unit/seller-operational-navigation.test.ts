import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const read = (path: string) => readFileSync(path, "utf8");

describe("seller operational navigation", () => {
  it("does not project Growth or CRM administration into the seller context", () => {
    const shell = read("src/components/eva/CrmWorkspaceShell.tsx");

    for (const label of ["Aquisição", "Lead Vault", "Campanhas", "Parceiros"]) {
      const section = shell.slice(shell.indexOf(`label: "${label}"`), shell.length);
      expect(section).toContain('hiddenInContexts: ["seller"]');
    }
    // Conversas e Transferências viraram abas do Inbox (Trem 3): o vendedor segue sem elas.
    expect(shell).not.toContain('label: "Conversas"');
    expect(shell).not.toContain('label: "Transferências"');
    const atendimento = read("src/lib/eva/atendimento-abas.ts");
    expect(atendimento).toContain('role === "seller" || role === "supervisor"');
  });

  it("registers the seller sales surface as a real CRM route", () => {
    const app = read("src/App.tsx");
    const salesPage = read("src/pages/v11/SellerSalesV11Page.tsx");

    expect(app).toContain('path="/crm/vendas"');
    expect(app).toContain("<SellerSalesV11Page />");
    expect(salesPage).toContain("listMyProposals(");
    expect(salesPage).toContain('title="Minhas vendas"');
    // The DB7 preview does not reflect the owner's commission rule (2026-10-16).
    expect(salesPage).not.toContain("eva_sales_preview_seller_period");
  });

  it("keeps Campaigns unavailable while a dual-role operator acts as seller", () => {
    const app = read("src/App.tsx");
    const guard = read("src/components/eva/SellerContextRouteGuard.tsx");

    expect(app).toContain("<SellerContextRouteGuard>");
    expect(guard).toContain('activeContext === "seller"');
    expect(guard).toContain('to="/crm/meu-dia"');
  });

  it("keeps Academy in the seller role-surface contract", () => {
    const registry = read("src/lib/eva/role-surface-registry.ts");
    const routes = read("src/lib/eva/v11/planned-routes.tsx");

    expect(registry).toContain('key: "seller.academy"');
    expect(routes).toContain('{ moduleKey: "academy", path: "/academy"');
  });
});
