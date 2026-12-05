import { describe, expect, it } from "vitest";
import { getVisibleSpaceDestinations, searchCLevelFunctions } from "@/lib/eva/c-level-navigation";
import { getDesktopEvaNavItems } from "@/components/eva/nav";
import type { FranquiaAcesso } from "@/lib/eva/franquia-acesso";
import {
  aplicarMenuPorPerfil,
  mostrarSeletorEmpresa,
  resolveHomePorPerfil,
  rotuloContextoDeTrabalho,
} from "@/lib/eva/menu-por-perfil";
import { isLegacyMenuHiddenHref } from "@/lib/eva/v11/hidden-workspaces";
import type { EvaV11RuntimeContext } from "@/lib/eva/v11/runtime";
import { EVA_V11_PLANNED_ROUTES } from "@/lib/eva/v11/planned-routes";
import { EVA_V11_MODULES } from "@/lib/eva/v11/modules";
import { resolveEvaPostLoginPath } from "@/lib/eva/v11/workspace-routing";

function ctx(
  flags: string[],
  roles: string[] = [],
  extra: Partial<EvaV11RuntimeContext> = {},
): EvaV11RuntimeContext {
  return {
    userId: "u",
    empresaId: "e",
    roles,
    positionKeys: [],
    capabilities: ["franchise.own.read", "sales.workspace.read", "org.read"],
    businessUnitIds: [],
    primaryBusinessUnitId: null,
    featureFlags: Object.fromEntries(flags.map((f) => [f, true])),
    ...extra,
  };
}

const acessoSupervisor: FranquiaAcesso = {
  vinculado: true,
  unidades: [{ businessUnitId: "b", nome: "Unidade", papel: "supervisor" }],
  businessUnitId: "b",
  papel: "supervisor",
  clevel: false,
  somenteFranquia: true,
  ocultarRotas: ["/financeiro", "/operacao", "/pessoas", "/produtos", "/trabalho", "/agents"],
  menuFranquia: ["/franquia"],
};
const acessoVendedor: FranquiaAcesso = { ...acessoSupervisor, papel: "vendedor" };

const titulos = (items: Array<{ title: string }>) => items.map((i) => i.title);

describe("menu por perfil", () => {
  const base = getDesktopEvaNavItems("franchise_manager", false, null);
  const entrada = (flags: string[], acesso: FranquiaAcesso | null, roles: string[]) => ({
    context: ctx(flags),
    roles,
    acesso,
    ownerCLevel: false,
  });

  it("com as flags desligadas devolve o menu de hoje, sem tirar nem pôr item", () => {
    const out = aplicarMenuPorPerfil(
      [...base],
      entrada([], acessoSupervisor, ["franchise_manager"]),
    );
    expect(out).toEqual(base);
    expect(titulos(out)).toContain("Financeiro");
  });

  it("tira o Financeiro da Yatta do gestor de franquia e mantém Minha Unidade", () => {
    const out = aplicarMenuPorPerfil(
      [...base],
      entrada(["eva.franquia_menu_acesso"], acessoSupervisor, ["franchise_manager"]),
    );
    expect(titulos(out)).not.toContain("Financeiro");
    expect(titulos(out)).not.toContain("Operação");
    expect(titulos(out)).not.toContain("Pessoas");
    expect(titulos(out)).toContain("Minha Unidade");
  });

  it("sem a resposta da RPC, o papel franchise_manager já esconde o Financeiro", () => {
    const out = aplicarMenuPorPerfil(
      [...base],
      entrada(["eva.franquia_menu_acesso"], null, ["franchise_manager"]),
    );
    expect(titulos(out)).not.toContain("Financeiro");
    expect(titulos(out)).toContain("Minha Unidade");
  });

  it("Juliana (vendedora, supervisora e gestora) não perde Minha Unidade em nenhum contexto", () => {
    const roles = ["franchise_manager", "supervisor", "seller"];
    for (const contexto of ["seller", "supervisor"] as const) {
      const baseCtx = getDesktopEvaNavItems(contexto, false, contexto);
      expect(titulos(baseCtx)).not.toContain("Minha Unidade");
      const out = aplicarMenuPorPerfil([...baseCtx], {
        ...entrada(["eva.franquia_menu_acesso"], acessoSupervisor, roles),
        activeContext: contexto,
      });
      expect(titulos(out)).toContain("Minha Unidade");
      expect(titulos(out)).not.toContain("Financeiro");
    }
  });

  it("supervisor promovido sem franchise_manager recebe o painel /franquia/unidade", () => {
    const semTelas: FranquiaAcesso = { ...acessoSupervisor, telasFranquia: false };
    const baseSup = getDesktopEvaNavItems("supervisor", false, "supervisor");
    const out = aplicarMenuPorPerfil([...baseSup], {
      ...entrada(["eva.franquia_menu_acesso"], semTelas, ["supervisor"]),
      activeContext: "supervisor",
    });
    expect(out.map((i) => i.href)).toContain("/franquia/unidade");
    expect(out.map((i) => i.href)).not.toContain("/franquia");
    const c = ctx(["eva.home_por_perfil"], ["supervisor"]);
    expect(
      resolveHomePorPerfil({ role: "supervisor", isCLevel: false, context: c, acesso: semTelas }),
    ).toBe("/franquia/unidade");
  });

  it("vendedor da franquia vê só o painel da unidade (a própria linha), sem áreas da Yatta", () => {
    const baseVend = getDesktopEvaNavItems("seller", false, "seller");
    const out = aplicarMenuPorPerfil([...baseVend], {
      ...entrada(["eva.franquia_menu_acesso"], acessoVendedor, ["seller"]),
      activeContext: "seller",
    });
    expect(out.map((i) => i.href)).toContain("/franquia/unidade");
    expect(out.map((i) => i.href)).not.toContain("/franquia");
    expect(titulos(out)).not.toContain("Financeiro");
  });

  it("não mexe no menu da Yatta (sales_manager e Diretoria) com a flag ligada", () => {
    const yatta = getDesktopEvaNavItems("sales_manager", false, null);
    const out = aplicarMenuPorPerfil([...yatta], {
      context: ctx(["eva.franquia_menu_acesso"]),
      roles: ["sales_manager"],
      acesso: null,
      ownerCLevel: false,
    });
    expect(out).toEqual(yatta);
    const exec = getDesktopEvaNavItems("c_level", true, null);
    expect(
      aplicarMenuPorPerfil([...exec], {
        context: ctx(["eva.franquia_menu_acesso", "eva.vendedor_ferramentas"]),
        roles: ["c_level"],
        acesso: null,
        ownerCLevel: true,
      }),
    ).toEqual(exec);
  });

  it("esconde /campaigns e /crm/lead-vault do menu só com a flag; a rota segue existindo", () => {
    expect(isLegacyMenuHiddenHref("/campaigns", ctx([]))).toBe(false);
    expect(isLegacyMenuHiddenHref("/campaigns", ctx(["eva.menu_sem_legado"]))).toBe(true);
    expect(isLegacyMenuHiddenHref("/crm/lead-vault", ctx(["eva.menu_sem_legado"]))).toBe(true);
    expect(isLegacyMenuHiddenHref("/crm/clientes", ctx(["eva.menu_sem_legado"]))).toBe(false);
    const out = aplicarMenuPorPerfil(
      [{ title: "Campanhas", href: "/campaigns", icon: base[0]!.icon }, ...base],
      entrada(["eva.menu_sem_legado"], null, ["admin"]),
    );
    expect(titulos(out)).not.toContain("Campanhas");
  });

  it("Diretoria: rota e item de menu de 'Quem fez o quê' só com a flag da F12", () => {
    const modulo = EVA_V11_MODULES.find((m) => m.path === "/gestao/historico-acoes");
    expect(modulo?.flag).toBe("eva.diretoria_historico_acoes");
    expect(EVA_V11_PLANNED_ROUTES.some((r) => r.path === "/gestao/historico-acoes")).toBe(true);
    const tudo = { capabilities: ["*"] };
    const desligado = getVisibleSpaceDestinations("company", ctx([], ["c_level"], tudo));
    const ligado = getVisibleSpaceDestinations(
      "company",
      ctx(["eva.diretoria_historico_acoes"], ["c_level"], tudo),
    );
    expect(desligado.map((d) => d.href)).not.toContain("/gestao/historico-acoes");
    expect(ligado.map((d) => d.href)).toContain("/gestao/historico-acoes");
    const busca = (flags: Record<string, boolean>) =>
      searchCLevelFunctions("quem fez", { capabilities: ["*"], featureFlags: flags }).map(
        (r) => r.href,
      );
    expect(busca({})).not.toContain("/gestao/historico-acoes");
    expect(busca({ "eva.diretoria_historico_acoes": true })).toContain("/gestao/historico-acoes");
  });

  it("módulos por empresa: empresa cliente só vê o que foi ligado para ela, e só com a flag de perfil", () => {
    const vendas = getDesktopEvaNavItems("admin", false, null);
    const hrefs = (flags: string[]) =>
      aplicarMenuPorPerfil([...vendas], {
        context: ctx(flags),
        roles: ["admin"],
        acesso: null,
        ownerCLevel: false,
      }).map((i) => i.href);
    expect(hrefs([])).toEqual(vendas.map((i) => i.href));
    expect(hrefs(["eva.modulo_empresa.crm"])).toEqual(vendas.map((i) => i.href));
    expect(hrefs(["eva.home_por_perfil"])).toEqual(vendas.map((i) => i.href));
    const filtrado = hrefs(["eva.home_por_perfil", "eva.modulo_empresa.crm"]);
    expect(filtrado.length).toBeGreaterThan(0);
    expect(filtrado.every((h) => h.startsWith("/crm"))).toBe(true);
  });

  it("Planejamento IA saiu do menu e das rotas (leva à Visão financeira)", () => {
    const rota = EVA_V11_PLANNED_ROUTES.find((r) => r.path === "/financeiro/planejamento");
    expect(rota).toBeDefined();
    expect(JSON.stringify(rota?.element.props)).toContain("/financeiro");
  });
});

describe("tela inicial por perfil", () => {
  const todas = ["eva.home_por_perfil"];

  it("com a flag desligada é exatamente o roteamento de hoje", () => {
    const c = ctx([], ["franchise_manager"]);
    expect(
      resolveHomePorPerfil({
        role: "franchise_manager",
        isCLevel: false,
        context: c,
        acesso: acessoVendedor,
      }),
    ).toBe(resolveEvaPostLoginPath({ role: "franchise_manager", isCLevel: false, context: c }));
  });

  it("Diretoria e empresa cliente (C-level) caem na Visão geral", () => {
    const c = ctx(todas, ["c_level"], { ownerCLevel: true, capabilities: ["*"] });
    expect(resolveHomePorPerfil({ role: "c_level", isCLevel: true, context: c })).toBe(
      "/dashboard",
    );
  });

  it("gestor de franquia cai na unidade", () => {
    const c = ctx([...todas, "eva.franchise_workspace"], ["franchise_manager"]);
    expect(
      resolveHomePorPerfil({
        role: "franchise_manager",
        isCLevel: false,
        context: c,
        acesso: acessoSupervisor,
      }),
    ).toBe("/franquia");
  });

  it("vendedor da franquia cai no Meu Dia", () => {
    const c = ctx(todas, ["seller"]);
    expect(
      resolveHomePorPerfil({ role: "seller", isCLevel: false, context: c, acesso: acessoVendedor }),
    ).toBe("/crm/meu-dia");
  });

  it("papel triplo entra na unidade e só vai ao Meu Dia ou Supervisão quando escolhe", () => {
    const c = ctx(
      [...todas, "eva.seller_workspace"],
      ["franchise_manager", "supervisor", "seller"],
    );
    const roles = {
      role: "supervisor" as const,
      isCLevel: false,
      context: c,
      acesso: acessoSupervisor,
    };
    expect(resolveHomePorPerfil({ ...roles, activeContext: "seller" })).toBe("/franquia");
    expect(
      resolveHomePorPerfil({ ...roles, activeContext: "seller", escolhaExplicita: true }),
    ).toBe("/crm/meu-dia");
    expect(
      resolveHomePorPerfil({ ...roles, activeContext: "supervisor", escolhaExplicita: true }),
    ).toBe("/supervisao");
  });

  it("modo vendedor (eva.vender_v1): o contexto vendedor abre em /vender; os outros não mudam", () => {
    const vender = "eva.vender_v1";
    const seller = ctx([...todas, vender], ["seller"]);
    expect(
      resolveHomePorPerfil({
        role: "seller",
        isCLevel: false,
        context: seller,
        acesso: acessoVendedor,
      }),
    ).toBe("/vender");
    // Também sem a home por perfil.
    expect(
      resolveHomePorPerfil({
        role: "seller",
        isCLevel: false,
        context: ctx([vender, "eva.seller_workspace"], ["seller"]),
      }),
    ).toBe("/vender");
    const triplo = ctx(
      [...todas, vender, "eva.seller_workspace"],
      ["franchise_manager", "supervisor", "seller"],
    );
    const roles = {
      role: "supervisor" as const,
      isCLevel: false,
      context: triplo,
      acesso: acessoSupervisor,
    };
    expect(resolveHomePorPerfil(roles)).toBe("/franquia");
    expect(
      resolveHomePorPerfil({ ...roles, activeContext: "seller", escolhaExplicita: true }),
    ).toBe("/vender");
    expect(
      resolveHomePorPerfil({ ...roles, activeContext: "supervisor", escolhaExplicita: true }),
    ).toBe("/supervisao");
    const diretoria = ctx([...todas, vender], ["c_level", "seller"], {
      ownerCLevel: true,
      capabilities: ["*"],
    });
    expect(resolveHomePorPerfil({ role: "c_level", isCLevel: true, context: diretoria })).toBe(
      "/dashboard",
    );
  });

  it("perfis da Yatta seguem o roteamento de sempre", () => {
    const c = ctx(todas, ["sales_manager"]);
    expect(resolveHomePorPerfil({ role: "sales_manager", isCLevel: false, context: c })).toBe(
      resolveEvaPostLoginPath({ role: "sales_manager", isCLevel: false, context: c }),
    );
    expect(resolveHomePorPerfil({ role: "client", isCLevel: false, context: c })).toBe(
      "/cliente/saude",
    );
  });
});

describe("empresa e rótulos", () => {
  it("esconde o seletor de empresa de quem só tem uma, e só com a flag", () => {
    expect(mostrarSeletorEmpresa(ctx([]), 1)).toBe(true);
    expect(mostrarSeletorEmpresa(ctx(["eva.home_por_perfil"]), 1)).toBe(false);
    expect(mostrarSeletorEmpresa(ctx(["eva.home_por_perfil"]), 2)).toBe(true);
  });

  it('usa o rótulo "Supervisor" só com a flag do menu da franquia', () => {
    expect(rotuloContextoDeTrabalho("supervisor", ctx([]))).toBeNull();
    expect(rotuloContextoDeTrabalho("supervisor", ctx(["eva.franquia_menu_acesso"]))).toBe(
      "Supervisor",
    );
    expect(rotuloContextoDeTrabalho("seller", ctx(["eva.franquia_menu_acesso"]))).toBe("Vendedor");
  });
});
