import { describe, expect, it } from "vitest";
import { getDesktopEvaNavItems } from "@/components/eva/nav";
import { C_LEVEL_SPACES } from "@/lib/eva/c-level-spaces";
import { EVA_V11_MODULES, isGlobalV11NavigationModule } from "@/lib/eva/v11/modules";
import { EVA_V11_PLANNED_ROUTES } from "@/lib/eva/v11/planned-routes";

describe("EVA V11 navigation consolidation", () => {
  it("keeps global navigation limited to cross-workspace destinations", () => {
    expect(isGlobalV11NavigationModule("management.home")).toBe(true);
    expect(isGlobalV11NavigationModule("franchise.home")).toBe(true);
    expect(isGlobalV11NavigationModule("admin.integrations")).toBe(true);
    expect(isGlobalV11NavigationModule("seller.home")).toBe(false);
    expect(isGlobalV11NavigationModule("finance.cash")).toBe(false);
    expect(isGlobalV11NavigationModule("management.team")).toBe(false);
  });

  it("keeps CRM, management and franchise workspace entry points unique", () => {
    expect(EVA_V11_MODULES.find((module) => module.key === "seller.home")?.path).toBe(
      "/crm/meu-dia",
    );
    expect(EVA_V11_MODULES.find((module) => module.key === "management.home")?.path).toBe(
      "/gestao",
    );
    expect(EVA_V11_MODULES.find((module) => module.key === "franchise.home")?.path).toBe(
      "/franquia",
    );
    expect(new Set(EVA_V11_MODULES.map((module) => module.path)).size).toBe(EVA_V11_MODULES.length);
  });

  it("registers each V11 module route behind its own route boundary", () => {
    const plannedModuleKeys = EVA_V11_MODULES.filter(
      (module) =>
        ![
          "academy",
          "academy.admin",
          "mobipedidos.gestao",
          "clinic.admin",
          "products.instances",
        ].includes(module.key),
    )
      .map((module) => module.key)
      .sort();
    expect(EVA_V11_PLANNED_ROUTES.map((route) => route.moduleKey).sort()).toEqual(
      plannedModuleKeys,
    );
    expect(new Set(EVA_V11_PLANNED_ROUTES.map((route) => route.path)).size).toBe(
      EVA_V11_PLANNED_ROUTES.length,
    );
  });

  it("uses the canonical six-space navigation instead of a parallel V11 menu", async () => {
    const { readFile } = await import("node:fs/promises");
    const { resolve } = await import("node:path");
    const read = (path: string) => readFile(resolve(process.cwd(), path), "utf8");
    const [sidebar, layout] = await Promise.all([
      read("src/components/AppSidebar.tsx"),
      read("src/components/AppLayout.tsx"),
    ]);

    expect(getDesktopEvaNavItems("c_level", true).map((item) => item.href)).toEqual([
      ...C_LEVEL_SPACES.map((space) => space.href),
      "/academy",
    ]);
    expect(getDesktopEvaNavItems("admin").map((item) => item.href)).not.toEqual(
      C_LEVEL_SPACES.map((space) => space.href),
    );
    expect(sidebar).not.toContain("useEvaV11Navigation");
    expect(layout).not.toContain("useEvaV11Navigation");
    expect(layout).toContain("getMobileBottomEvaNavItems(");
    expect(layout).toContain('to="/"');
    expect(layout).not.toContain('to="/dashboard"');
  });
});
