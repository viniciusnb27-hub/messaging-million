import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

import { CRM_WORKSPACE_NAVIGATION } from "@/components/eva/CrmWorkspaceShell";
import { DEMO_SCREENS_ENABLED, isDemoScreenHref } from "@/lib/eva/demo-screens";

const read = (path: string) => readFileSync(path, "utf8");

describe("demo-data screens stay hidden by default", () => {
  it("is off unless VITE_EVA_SHOW_DEMO_SCREENS=true", () => {
    expect(DEMO_SCREENS_ENABLED).toBe(false);
    expect(isDemoScreenHref("/crm/lead-vault")).toBe(true);
    expect(isDemoScreenHref("/sistema/infraestrutura")).toBe(true);
    expect(isDemoScreenHref("/crm/clientes")).toBe(false);
  });

  it("removes Lead Vault from the CRM navigation", () => {
    expect(CRM_WORKSPACE_NAVIGATION.map((item) => item.href)).not.toContain("/crm/lead-vault");
  });

  it("gates both routes and their links on the flag", () => {
    const app = read("src/App.tsx");
    expect(app).toMatch(/DEMO_SCREENS_ENABLED \? \(\s*<InfrastructureControlV11Page \/>/);
    expect(app).toMatch(/DEMO_SCREENS_ENABLED \? \(\s*<CrmWorkspaceShell>\s*<LeadVaultPage/);
    expect(read("src/lib/eva/c-level-navigation.ts")).toContain("isDemoScreenHref");
    expect(read("src/pages/v11/CLevelSpacesPage.tsx")).toContain("DEMO_SCREENS_ENABLED");
  });
});
