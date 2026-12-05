import { describe, expect, it } from "vitest";
import { parseTenantConfig, resolveModules, type PlatformModule } from "@yatta/tenant-config";
import celomarTenant from "../../../tenants/celomar-patrimonio.json";
import flowTenant from "../../../tenants/eva-flow.json";
import lutoTenant from "../../../tenants/luto-cruzeiro.json";
import { buildNavigation, isNavItemActive, resolvePageTitle } from "../src/components/navigation";
import {
  brandInitials,
  documentTitle,
  loginTagline,
  readableTextColor,
} from "../src/config/branding";

function contextFor(raw: unknown) {
  const tenant = parseTenantConfig(raw);
  const modules = new Set(resolveModules(tenant.modules));
  return {
    tenant,
    hasModule: (module: PlatformModule) => modules.has(module),
    isFlow: tenant.product.commercialProductCode === "EVA_FLOW",
  };
}

function summarize(groups: ReturnType<typeof buildNavigation>) {
  return groups.map((group) => ({
    label: group.label,
    items: group.items.map((item) => `${item.label} ${item.to}`),
  }));
}

describe("menu lateral por tenant", () => {
  it("organiza o Celomar em grupos de veículos, financeiro e configurações", () => {
    const { hasModule, isFlow } = contextFor(celomarTenant);

    expect(summarize(buildNavigation({ hasModule, isFlow }))).toEqual([
      { label: "Início", items: ["Início /"] },
      {
        label: "Veículos",
        items: [
          "Estoque /estoque",
          "Vendas /vendas-veiculos",
          "Locações /locacoes-veiculos",
          "Despesas /despesas-ativos",
        ],
      },
      {
        label: "Financeiro",
        items: [
          "Recebíveis /recebiveis",
          "Operações de cobrança /cobrancas/operacoes",
          "Financeiro /financeiro",
        ],
      },
      { label: "Clientes", items: ["Clientes e empresas /clientes"] },
      {
        label: "Contratos",
        items: ["Contratos /contratos", "Modelos de documentos /modelos-documentos"],
      },
      {
        label: "Configurações",
        items: [
          "Configurações /configuracoes",
          "Integrações /integracoes",
          "Régua de cobrança /notificacoes",
          "Importações /importacoes",
        ],
      },
    ]);
  });

  it("esconde entradas de veículos cujos módulos estão desligados", () => {
    const modules = new Set<PlatformModule>(
      resolveModules(["dashboard", "vehicle_rentals", "settings"]),
    );
    const groups = buildNavigation({ hasModule: (module) => modules.has(module), isFlow: false });
    const paths = groups.flatMap((group) => group.items.map((item) => item.to));

    expect(paths).toContain("/estoque");
    expect(paths).toContain("/locacoes-veiculos");
    expect(paths).not.toContain("/vendas-veiculos");
    expect(paths).not.toContain("/despesas-ativos");
    expect(paths).not.toContain("/notificacoes");
  });

  it("mantém módulos fora do layout de veículos em Outros módulos", () => {
    const modules = new Set<PlatformModule>(
      resolveModules(["dashboard", "vehicle_sales", "property_leases", "telemedicine"]),
    );
    const groups = buildNavigation({ hasModule: (module) => modules.has(module), isFlow: false });
    const others = groups.find((group) => group.label === "Outros módulos");

    expect(others?.items.map((item) => item.to)).toEqual(
      expect.arrayContaining(["/telemedicina", "/locacoes-imoveis"]),
    );
    expect(others?.items.map((item) => item.to)).not.toContain("/patrimonio");
    expect(others?.items.map((item) => item.to)).not.toContain("/produtos");
  });

  it("preserva o menu do Cruzeiro Life sem termos em inglês", () => {
    const { hasModule, isFlow } = contextFor(lutoTenant);
    const groups = buildNavigation({ hasModule, isFlow });
    const labels = groups.flatMap((group) => group.items.map((item) => item.label));

    expect(groups.map((group) => group.label)).toEqual(["Operação", "Gestão", "Gestão de Imóveis"]);
    expect(labels).toContain("Fluxos de trabalho");
    expect(labels).not.toContain("Workflows");
    expect(labels).not.toContain("Estoque");
  });

  it("mantém o EVA Flow com o catálogo de módulos e imóveis", () => {
    const { hasModule, isFlow } = contextFor(flowTenant);
    const groups = buildNavigation({ hasModule, isFlow });
    const labels = groups.flatMap((group) => group.items.map((item) => item.label));

    expect(labels).toEqual(expect.arrayContaining(["Módulos da EVA Flow", "Imóveis", "Locações"]));
    expect(groups.map((group) => group.label)).toContain("Gestão de Imóveis");
  });

  it("marca o item ativo também nas sub-rotas", () => {
    expect(isNavItemActive({ to: "/" }, "/clientes")).toBe(false);
    expect(isNavItemActive({ to: "/" }, "/")).toBe(true);
    expect(isNavItemActive({ to: "/clientes" }, "/clientes/123")).toBe(true);
    expect(isNavItemActive({ to: "/cobrancas/operacoes" }, "/cobrancas")).toBe(false);
  });
});

describe("identidade do parceiro", () => {
  it("monta o título da aba com o nome do parceiro", () => {
    const { tenant } = contextFor(celomarTenant);

    expect(documentTitle(tenant.branding)).toBe("Celomar — Patrimônio e Recebíveis");
    expect(documentTitle(tenant.branding, "Recebíveis")).toBe("Recebíveis · Celomar");
    expect(documentTitle(tenant.branding, "Celomar")).toBe("Celomar — Patrimônio e Recebíveis");
  });

  it("gera iniciais e cor de texto legível para o selo", () => {
    expect(brandInitials("Celomar")).toBe("CE");
    expect(brandInitials("Cruzeiro Life")).toBe("CL");
    expect(brandInitials("Ótica São João")).toBe("OS");
    expect(readableTextColor("#101A2E")).toBe("#ffffff");
    expect(readableTextColor("#F4F6FA")).toBe("#101a2e");
  });

  it("descreve a operação do parceiro na tela de login", () => {
    expect(loginTagline(contextFor(celomarTenant).hasModule)).toContain("veículos");
    expect(loginTagline(contextFor(lutoTenant).hasModule)).toContain("benefícios");
  });
});

describe("Produtos e área interna no menu", () => {
  it("só mostra Produtos quando o catálogo foi contratado, não como dependência", () => {
    const modules = new Set<PlatformModule>(resolveModules(["dashboard", "contracts"]));
    const hasModule = (module: PlatformModule) => modules.has(module);
    expect(hasModule("catalog")).toBe(true);
    const contracted = new Set<PlatformModule>(["dashboard", "contracts"]);
    const paths = buildNavigation({
      hasModule,
      isFlow: false,
      isContracted: (module) => contracted.has(module),
    }).flatMap((group) => group.items.map((item) => item.to));
    expect(paths).toContain("/contratos");
    expect(paths).not.toContain("/produtos");
  });

  it("mantém Produtos para o Luto, que contrata o catálogo", () => {
    const { tenant, hasModule, isFlow } = contextFor(lutoTenant);
    const contracted = new Set(tenant.modules);
    const paths = buildNavigation({
      hasModule,
      isFlow,
      isContracted: (module) => contracted.has(module),
    }).flatMap((group) => group.items.map((item) => item.to));
    expect(paths).toContain("/produtos");
  });
});

describe("título do topo", () => {
  const celomar = contextFor(celomarTenant);
  const luto = contextFor(lutoTenant);
  const title = (pathname: string, search = "", ctx = celomar) =>
    resolvePageTitle({
      pathname,
      search,
      hasModule: ctx.hasModule,
      isFlow: ctx.isFlow,
      fallback: ctx.tenant.branding.shortName,
    });

  it("dá nome às rotas novas do Celomar", () => {
    expect(title("/estoque")).toBe("Estoque de veículos");
    expect(title("/cobrancas/operacoes")).toBe("Operações de cobrança");
    expect(title("/operacoes/nova")).toBe("Nova operação · Cliente ou empresa");
    expect(title("/operacoes/nova", "?tipo=vehicle-sale")).toBe("Nova operação · Venda de veículo");
    expect(title("/operacoes/nova", "tipo=vehicle-rental&assetId=1")).toBe(
      "Nova operação · Locação de veículo",
    );
    expect(title("/operacoes/nova", "?tipo=vehicle")).toBe("Nova operação · Cadastro de veículo");
    expect(title("/operacoes/nova", "?tipo=expense")).toBe("Nova operação · Despesa de ativo");
    expect(title("/operacoes/nova", "?tipo=desconhecido")).toBe("Nova operação");
  });

  it("sub-rotas herdam o título da rota-mãe em vez do nome do parceiro", () => {
    expect(title("/cobrancas/operacoes/123")).toBe("Operações de cobrança");
    expect(title("/estoque/abc")).toBe("Estoque de veículos");
    expect(title("/locacoes-veiculos/123")).toBe("Locações de veículos");
    expect(title("/clientes/123")).toBe("Detalhes do cliente");
    expect(title("/rota-inexistente")).toBe("Celomar");
  });

  it("preserva os títulos do Luto", () => {
    expect(title("/clientes/123", "", luto)).toBe("Detalhes do cliente");
    expect(title("/equipe", "", luto)).toBe("Gestão de vendedores");
    expect(title("/notificacoes", "", luto)).toBe("Notificações");
    expect(title("/notificacoes")).toBe("Régua de cobrança");
  });
});
