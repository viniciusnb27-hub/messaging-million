import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { getDesktopEvaNavItems } from "@/components/eva/nav";
import { C_LEVEL_SPACES } from "@/lib/eva/c-level-spaces";

const sidebarSource = readFileSync("src/components/AppSidebar.tsx", "utf8");
const financeShellSource = readFileSync("src/components/eva/FinanceWorkspaceShell.tsx", "utf8");

describe("Canonical executive navigation", () => {
  it("keeps Empresa and a single Financeiro entry in the executive rail", () => {
    const items = getDesktopEvaNavItems("c_level", true);
    const companyIndex = items.findIndex((item) => item.href === "/empresa");

    expect(items[companyIndex]).toMatchObject({ title: "Empresa", href: "/empresa" });
    expect(companyIndex).toBeGreaterThanOrEqual(0);
    expect(items.filter((item) => item.title === "Financeiro")).toHaveLength(1);
    expect(items.find((item) => item.title === "Financeiro")?.href).toBe("/financeiro");
    expect(items.map((item) => item.href)).toEqual([
      ...C_LEVEL_SPACES.map((space) => space.href),
      "/academy",
    ]);
  });

  it("sends the legacy /erp path to the finance management screen", () => {
    const app = readFileSync("src/App.tsx", "utf8").replace(/\s+/g, " ");
    expect(app).toContain('path="/erp/*" element={<Navigate to="/financeiro" replace />}');
  });

  it("keeps Financeiro visible for seller and supervisor profiles", () => {
    for (const role of ["seller", "supervisor"] as const) {
      expect(getDesktopEvaNavItems(role)).toEqual(
        expect.arrayContaining([
          expect.objectContaining({ title: "Financeiro", href: "/financeiro" }),
        ]),
      );
    }
  });

  it("keeps executive navigation canonical while allowing contextual filtering", () => {
    expect(sidebarSource).toContain(
      "const railItems = isExecutive ? contextualItems : contextualItems.slice(0, 5)",
    );
    expect(sidebarSource).not.toContain("EXECUTIVE_RAIL_HREFS");
    expect(sidebarSource).not.toContain("useEvaV11Navigation");
  });

  it("names the grouped workspace as the EVA financial view", () => {
    expect(financeShellSource).toContain('label: "Visão financeira"');
    expect(financeShellSource).not.toContain("EVA Finance");
  });
});
