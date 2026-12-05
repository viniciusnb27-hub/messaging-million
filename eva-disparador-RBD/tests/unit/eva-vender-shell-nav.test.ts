import { describe, expect, it } from "vitest";
import {
  aplicarVenderNoMenu,
  getDesktopEvaNavItems,
  getMobileBottomEvaNavItems,
} from "@/components/eva/nav";
import {
  EVA_ROLE_SURFACE_REGISTRY,
  getEvaRoleSurfaceForPath,
  resolveEvaRoleSurfaceRoute,
} from "@/lib/eva/role-surface-registry";
import { getEvaV11Module } from "@/lib/eva/v11/modules";
import { isEvaV11ModuleAllowed } from "@/lib/eva/v11/module-access";
import { EVA_V11_PLANNED_ROUTES } from "@/lib/eva/v11/planned-routes";
import type { EvaV11RuntimeContext } from "@/lib/eva/v11/runtime";

const runtime = (
  featureFlags: Record<string, boolean> = {},
  roles: string[] = ["seller"],
): EvaV11RuntimeContext => ({
  userId: "user-1",
  empresaId: "empresa-1",
  roles,
  positionKeys: [],
  capabilities: ["sales.workspace.read"],
  businessUnitIds: [],
  primaryBusinessUnitId: null,
  featureFlags,
});

const sellerMenu = () => [
  ...getDesktopEvaNavItems("seller", false, "seller"),
  {
    title: "Pipeline",
    href: "/crm",
    icon: getDesktopEvaNavItems("seller", false, "seller")[0]!.icon,
  },
];

describe("modo vendedor: menu e registro", () => {
  it("flag desligada: nada muda", () => {
    const items = sellerMenu();
    expect(aplicarVenderNoMenu(items, runtime(), "seller")).toBe(items);
    expect(aplicarVenderNoMenu(items, null, "seller")).toBe(items);
    for (const surface of EVA_ROLE_SURFACE_REGISTRY) {
      expect(resolveEvaRoleSurfaceRoute(surface, runtime())).toBe(surface.route);
    }
  });

  it("flag ligada: Meu Dia, vendas e clientes vão para /vender e o Pipeline sai", () => {
    const hrefs = aplicarVenderNoMenu(
      sellerMenu(),
      runtime({ "eva.vender_v1": true }),
      "seller",
    ).map((item) => item.href);
    expect(hrefs).toEqual(["/vender", "/inbox", "/vender/clientes", "/vender/vendas", "/academy"]);
  });

  it("flag ligada: rótulos batem com as telas (Hoje, Carteira, Minhas vendas)", () => {
    const titles = aplicarVenderNoMenu(sellerMenu(), runtime({ "eva.vender_v1": true }), "seller")
      .filter((item) => item.href.startsWith("/vender"))
      .map((item) => item.title);
    expect(titles).toEqual(["Hoje", "Carteira", expect.stringMatching(/vendas/i)]);
  });

  it("Campo entra logo depois de Vendas só com as duas flags", () => {
    const hrefs = (flags: Record<string, boolean>) =>
      aplicarVenderNoMenu(sellerMenu(), runtime(flags), "seller").map((item) => item.href);
    expect(hrefs({ "eva.vender_campo": true })).not.toContain("/vender/campo");
    expect(hrefs({ "eva.vender_v1": true })).not.toContain("/vender/campo");
    const both = aplicarVenderNoMenu(
      sellerMenu(),
      runtime({ "eva.vender_v1": true, "eva.vender_campo": true }),
      "seller",
    );
    expect(both.map((item) => item.href)).toEqual([
      "/vender",
      "/inbox",
      "/vender/clientes",
      "/vender/vendas",
      "/vender/campo",
      "/academy",
    ]);
    expect(both.find((item) => item.href === "/vender/campo")?.title).toBe("Campo");
    // Barra inferior do celular: os 3 primeiros + Academy (atalho fixo, decisão do dono 09/11);
    // Vendas e Campo ficam no Mais.
    expect(
      getMobileBottomEvaNavItems("seller", false, "seller", both).map((item) => item.href),
    ).toEqual(["/vender", "/inbox", "/vender/clientes", "/academy"]);
    // Sem a capacidade do módulo vender.field, Campo não entra.
    const semCapacidade = {
      ...runtime({ "eva.vender_v1": true, "eva.vender_campo": true }),
      capabilities: [],
    };
    expect(
      aplicarVenderNoMenu(sellerMenu(), semCapacidade, "seller").map((item) => item.href),
    ).not.toContain("/vender/campo");
  });

  it("flag ligada não mexe no menu do supervisor", () => {
    const items = getDesktopEvaNavItems("supervisor", false, "supervisor");
    expect(aplicarVenderNoMenu(items, runtime({ "eva.vender_v1": true }), "supervisor")).toBe(
      items,
    );
  });

  it("reconhece as rotas novas, com as fixas vencendo /vender/:leadId", () => {
    expect(getEvaRoleSurfaceForPath("/vender", "seller")?.key).toBe("seller.day");
    expect(getEvaRoleSurfaceForPath("/vender/abc", "seller")?.key).toBe("seller.day");
    expect(getEvaRoleSurfaceForPath("/vender/vendas", "seller")?.key).toBe("seller.sales");
    expect(getEvaRoleSurfaceForPath("/vender/clientes", "seller")?.key).toBe("seller.customers");
    expect(getEvaRoleSurfaceForPath("/vender/campo", "seller")?.key).toBe("seller.field");
    expect(getEvaRoleSurfaceForPath("/crm/meu-dia", "seller")?.key).toBe("seller.day");
  });

  it("registra as cinco rotas atrás das flags", () => {
    const paths = EVA_V11_PLANNED_ROUTES.map((route) => route.path);
    for (const path of [
      "/vender",
      "/vender/:leadId",
      "/vender/vendas",
      "/vender/clientes",
      "/vender/campo",
    ]) {
      expect(paths.filter((p) => p === path)).toHaveLength(1);
    }
    const home = getEvaV11Module("vender.home");
    expect(isEvaV11ModuleAllowed(home, runtime())).toBe(false);
    expect(isEvaV11ModuleAllowed(home, runtime({ "eva.vender_v1": true }))).toBe(true);
    expect(isEvaV11ModuleAllowed(home, runtime({ "eva.vender_v1": true }, ["client"]))).toBe(false);
    const field = getEvaV11Module("vender.field");
    expect(isEvaV11ModuleAllowed(field, runtime({ "eva.vender_v1": true }))).toBe(false);
    expect(isEvaV11ModuleAllowed(field, runtime({ "eva.vender_campo": true }))).toBe(true);
  });
});
