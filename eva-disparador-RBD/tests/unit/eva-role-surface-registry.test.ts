import { describe, expect, it } from "vitest";
import {
  canAccessEvaRoleSurface,
  EVA_ROLE_SURFACE_REGISTRY,
  getAvailableEvaWorkContexts,
  getDefaultEvaWorkContext,
  getEvaRoleSurfaceForPath,
  getEvaRoleSurfaceHome,
} from "@/lib/eva/role-surface-registry";
import { getDesktopEvaNavItems, getMobileBottomEvaNavItems } from "@/components/eva/nav";

const runtime = (capabilities: string[], featureFlags: Record<string, boolean> = {}) => ({
  userId: "user-1",
  empresaId: "empresa-1",
  roles: ["seller"],
  positionKeys: [],
  capabilities,
  businessUnitIds: [],
  primaryBusinessUnitId: null,
  featureFlags,
});

describe("EVA role surface registry", () => {
  it("keeps seller and supervisor surfaces in one ordered registry", () => {
    expect(EVA_ROLE_SURFACE_REGISTRY.map((surface) => surface.key)).toEqual([
      "seller.day",
      "seller.conversations",
      "seller.customers",
      "seller.sales",
      "seller.field",
      "seller.academy",
      "supervisor.home",
      "supervisor.work",
      "supervisor.team",
      "supervisor.customers",
      "supervisor.sales",
      "supervisor.academy",
      "supervisor.results",
    ]);
    // Vendedor e supervisor compartilham a Academy nativa (/academy); as demais rotas são únicas.
    const routes = EVA_ROLE_SURFACE_REGISTRY.map((surface) => surface.route);
    expect(routes.filter((route) => route === "/academy")).toHaveLength(2);
    expect(new Set(routes).size).toBe(routes.length - 1);
  });

  it("projects the explicit active context into seller and supervisor navigation", () => {
    expect(getDesktopEvaNavItems("seller", false, "seller").map((item) => item.href)).toEqual([
      "/crm/meu-dia",
      "/inbox",
      "/crm/clientes",
      "/crm/vendas",
      "/academy",
    ]);
    expect(
      getDesktopEvaNavItems("supervisor", false, "supervisor").map((item) => item.href),
    ).toEqual([
      "/supervisao",
      "/supervisao/trabalho",
      "/supervisao/equipe",
      "/supervisao/clientes",
      "/supervisao/vendas",
      "/academy",
      "/supervisao/resultados",
    ]);
    expect(
      getMobileBottomEvaNavItems("supervisor", false, "supervisor").map((item) => item.href),
    ).toEqual([
      "/supervisao",
      "/supervisao/trabalho",
      "/supervisao/equipe",
      // Decisão do dono (09/11): Academy é atalho fixo do celular; Clientes vai para o Mais.
      "/academy",
    ]);
    expect(
      getDesktopEvaNavItems("supervisor", false, "supervisor").map((item) => item.href),
    ).not.toContain("/trabalho");
  });

  it("does not expand capabilities when switching a dual-role context", () => {
    expect(getAvailableEvaWorkContexts(["seller", "supervisor"], "supervisor")).toEqual([
      "seller",
      "supervisor",
    ]);
    expect(getDefaultEvaWorkContext(["seller", "supervisor"], "supervisor", "seller")).toBe(
      "seller",
    );
    expect(getEvaRoleSurfaceHome(["seller", "supervisor"], "supervisor", "supervisor")).toBe(
      "/supervisao",
    );
  });

  it("keeps seller.field behind both vender flags and out of the base menu", () => {
    const field = EVA_ROLE_SURFACE_REGISTRY.find((surface) => surface.key === "seller.field");
    expect(field).toMatchObject({
      route: "/vender/campo",
      label: "Campo",
      experience: "seller",
      featureFlags: ["eva.vender_v1", "eva.vender_campo"],
      requiredCapabilities: ["sales.workspace.read"],
    });
    const sales = EVA_ROLE_SURFACE_REGISTRY.find((surface) => surface.key === "seller.sales");
    const academy = EVA_ROLE_SURFACE_REGISTRY.find((surface) => surface.key === "seller.academy");
    expect(field!.desktopPriority).toBe(sales!.desktopPriority + 1);
    expect(academy!.desktopPriority).toBeGreaterThan(field!.desktopPriority);
    const read = ["sales.workspace.read"];
    expect(canAccessEvaRoleSurface(field, runtime(read, { "eva.vender_v1": true }))).toBe(false);
    expect(canAccessEvaRoleSurface(field, runtime(read, { "eva.vender_campo": true }))).toBe(false);
    expect(
      canAccessEvaRoleSurface(
        field,
        runtime(read, { "eva.vender_v1": true, "eva.vender_campo": true }),
      ),
    ).toBe(true);
    expect(getDesktopEvaNavItems("seller", false, "seller").map((item) => item.href)).not.toContain(
      "/vender/campo",
    );
  });

  it("identifies direct links and applies the existing capability/flag gates", () => {
    const sellerDay = getEvaRoleSurfaceForPath("/crm/meu-dia", "seller");
    expect(sellerDay?.key).toBe("seller.day");
    expect(
      canAccessEvaRoleSurface(
        sellerDay,
        runtime(["sales.workspace.read"], {
          "eva.seller_workspace": false,
        }),
      ),
    ).toBe(false);
    expect(
      canAccessEvaRoleSurface(
        sellerDay,
        runtime(["sales.workspace.read"], {
          "eva.seller_workspace": true,
        }),
      ),
    ).toBe(true);
    expect(getEvaRoleSurfaceForPath("/supervisao/resultados", "seller")).toBeNull();
  });
});
