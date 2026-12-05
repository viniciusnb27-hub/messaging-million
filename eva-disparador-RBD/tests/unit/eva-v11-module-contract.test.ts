import { describe, expect, it } from "vitest";
import { EVA_V11_MODULES } from "@/lib/eva/v11/modules";
import { EVA_V11_PLANNED_ROUTES } from "@/lib/eva/v11/planned-routes";
import { EVA_V11_FEATURE_FLAGS } from "@/lib/eva/v11/runtime";

describe("EVA V11 module contract", () => {
  const nativeAcademyModuleKey = "academy";
  const plannedModules = EVA_V11_MODULES.filter(
    (module) =>
      ![
        nativeAcademyModuleKey,
        "academy.admin",
        "mobipedidos.gestao",
        "clinic.admin",
        // Tela do espaço Produtos (/produtos/instancias), com rota própria e guarda por flag.
        "products.instances",
      ].includes(module.key),
  );

  it("keeps module keys and paths unique", () => {
    expect(new Set(EVA_V11_MODULES.map((module) => module.key)).size).toBe(EVA_V11_MODULES.length);
    expect(new Set(EVA_V11_MODULES.map((module) => module.path)).size).toBe(EVA_V11_MODULES.length);
  });

  it("puts every planned module behind a declared feature flag", () => {
    const flags = new Set<string>(EVA_V11_FEATURE_FLAGS);
    for (const module of plannedModules) expect(flags.has(module.flag)).toBe(true);
  });

  it("never exposes a planned module without a capability", () => {
    for (const module of plannedModules) expect(module.capability.trim().length).toBeGreaterThan(0);
    expect(EVA_V11_MODULES.find((module) => module.key === "academy.admin")?.capability).toBe(
      "academy.content.publish",
    );
  });

  it("keeps every planned route inside an explicit EVA namespace", () => {
    for (const module of plannedModules) {
      expect(
        module.path.startsWith("/seller") ||
          module.path.startsWith("/crm") ||
          module.path.startsWith("/gestao") ||
          module.path.startsWith("/financeiro") ||
          module.path.startsWith("/franquia") ||
          module.path.startsWith("/juridico") ||
          module.path.startsWith("/admin") ||
          module.path.startsWith("/agentes") ||
          module.path.startsWith("/vender"),
      ).toBe(true);
    }
  });

  it("keeps the navigation inventory and registered V11 routes in lockstep", () => {
    expect(EVA_V11_PLANNED_ROUTES.map((route) => route.moduleKey).sort()).toEqual(
      plannedModules.map((module) => module.key).sort(),
    );
    expect(new Set(EVA_V11_PLANNED_ROUTES.map((route) => route.path)).size).toBe(
      EVA_V11_PLANNED_ROUTES.length,
    );
    expect(EVA_V11_MODULES.find((module) => module.key === nativeAcademyModuleKey)?.path).toBe(
      "/academy",
    );
  });
});

describe("Academy aberta a todos os papéis", () => {
  it("módulo e menu incluem seller, supervisor, gestores, c_level e admin", async () => {
    const { getVisibleEvaNavItems } = await import("@/components/eva/nav");
    const roles = [
      "seller",
      "supervisor",
      "sales_manager",
      "franchise_manager",
      "c_level",
      "admin",
    ] as const;
    const academy = EVA_V11_MODULES.find((module) => module.key === "academy");
    for (const role of roles) {
      expect(academy?.roles).toContain(role);
      if (role === "seller" || role === "supervisor") continue;
      expect(getVisibleEvaNavItems(role).map((item) => item.href)).toContain("/academy");
    }
    expect(getVisibleEvaNavItems("c_level", true).map((item) => item.href)).toContain("/academy");
  });
});
