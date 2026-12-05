import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";
import { getEvaPreservedTools } from "@/lib/eva/navigation-migration";

const read = (path: string) => readFileSync(resolve(process.cwd(), path), "utf8");

describe("CRM unified navigation", () => {
  it("keeps one primary CRM workspace and groups its operating choices", () => {
    const shell = read("src/components/eva/CrmWorkspaceShell.tsx");

    expect(shell).toContain('label="Clientes e Vendas"');
    expect(shell).toContain('group: "Operar"');
    expect(shell).toContain('group: "Crescer"');
    // Sem bloco Administração (pedidos 27 e 28, 26/10); Histórico e Transferências moram nas abas do Inbox.
    expect(shell).not.toContain('group: "Administração"');
    expect(shell).not.toContain('href: "/logs"');
    expect(shell).not.toContain('href: "/transfers"');
    expect(shell).toContain('href: "/inbox"');
    expect(shell).toContain('href: "/crm/clientes"');
    expect(shell).toContain('href: "/crm"');
  });

  it("keeps Customer360 as the customer detail and avoids repeating primary CRM links", () => {
    const customers = read("src/pages/v11/CustomersCockpitV11Page.tsx");
    const detail = read("src/pages/v11/Customer360V11Page.tsx");

    expect(customers).toContain('title="Clientes"');
    expect(customers).toContain("Abrir visão 360");
    expect(customers).toContain("compact");
    expect(customers).toContain('"/crm"');
    expect(detail).toContain("Visão 360 do cliente");
  });

  it("preserves every legacy customer tool and does not expand seller discovery", () => {
    expect(getEvaPreservedTools("customers", "seller").map((tool) => tool.legacyPath)).toEqual([
      "/crm",
    ]);
    expect(getEvaPreservedTools("customers", "c_level").map((tool) => tool.legacyPath)).toEqual(
      expect.arrayContaining(["/crm", "/campaigns"]),
    );
    // E-mails e Prospecção foram escondidas pelo dono (26/10, item 14).
    const cLevel = getEvaPreservedTools("customers", "c_level").map((tool) => tool.legacyPath);
    expect(cLevel).not.toContain("/emails");
    expect(cLevel).not.toContain("/prospecting");
  });
});
