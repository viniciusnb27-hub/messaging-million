import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const read = (path: string) => readFileSync(path, "utf8");

describe("all-in canonical navigation", () => {
  it("promotes Lead Vault and redirects the historical campaign anchor", () => {
    const app = read("src/App.tsx");
    const shell = read("src/components/eva/CrmWorkspaceShell.tsx");
    const campaigns = read("src/pages/CampaignManagerPage.tsx");
    expect(app).toContain('path="/crm/lead-vault"');
    expect(shell).toContain('href: "/crm/lead-vault"');
    expect(campaigns).toContain('window.location.hash === "#lead-vault"');
    expect(campaigns).toContain('navigate("/crm/lead-vault", { replace: true })');
  });

  it("registers the read-only infrastructure control page", () => {
    const app = read("src/App.tsx");
    const spaces = read("src/pages/v11/CLevelSpacesPage.tsx");
    expect(app).toContain('path="/sistema/infraestrutura"');
    expect(spaces).toContain('href: "/sistema/infraestrutura"');
    expect(spaces).toContain("dados de demonstração, sem coleta remota");
  });
});
