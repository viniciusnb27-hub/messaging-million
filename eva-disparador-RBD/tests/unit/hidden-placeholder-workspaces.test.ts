import { existsSync, readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { C_LEVEL_SPACES } from "@/lib/eva/c-level-spaces";

import { getVisibleEvaNavItems } from "@/components/eva/nav";
import {
  HIDDEN_PLACEHOLDER_WORKSPACES,
  getHiddenWorkspaceRedirect,
  isHiddenWorkspaceHref,
  HIDDEN_APP_ROUTES,
} from "@/lib/eva/v11/hidden-workspaces";
import { EVA_OPERATING_DOMAIN_ROUTES, EVA_V11_PLANNED_ROUTES } from "@/lib/eva/v11/planned-routes";

describe("hidden placeholder workspaces", () => {
  it("keeps franchise/reseller workspaces visible", () => {
    for (const path of ["/franquia", "/franquia/bi", "/franquia/financeiro", "/gestao/franquias"]) {
      expect(isHiddenWorkspaceHref(path)).toBe(false);
    }
  });

  it("never redirects a hidden path to another hidden path", () => {
    for (const target of Object.values(HIDDEN_PLACEHOLDER_WORKSPACES)) {
      expect(isHiddenWorkspaceHref(target)).toBe(false);
    }
  });

  it("matches paths with query, hash or trailing slash", () => {
    expect(getHiddenWorkspaceRedirect("/crm/propostas?x=1")).toBe("/crm/clientes");
    expect(getHiddenWorkspaceRedirect("/pessoas/")).toBe("/gestao/equipe");
    expect(getHiddenWorkspaceRedirect("/crm/clientes")).toBeNull();
  });

  it("removes hidden hubs from the main navigation", () => {
    const hrefs = getVisibleEvaNavItems("admin").map((item) => item.href);
    expect(hrefs).not.toContain("/trabalho");
    expect(hrefs).not.toContain("/pessoas");
    expect(hrefs).toContain("/crm/clientes");
  });

  it("redirects every hidden route instead of rendering the placeholder", () => {
    const routes = [...EVA_V11_PLANNED_ROUTES, ...EVA_OPERATING_DOMAIN_ROUTES];
    const appRoutes = new Set<string>(HIDDEN_APP_ROUTES);
    for (const path of Object.keys(HIDDEN_PLACEHOLDER_WORKSPACES)) {
      if (appRoutes.has(path)) continue;
      const route = routes.find((candidate) => candidate.path === path);
      expect(route, path).toBeDefined();
      const element = route?.element as { props?: { to?: string } } | undefined;
      expect(element?.props?.to, path).toBe(HIDDEN_PLACEHOLDER_WORKSPACES[path]);
    }
  });
});

describe("telas escondidas por decisão do dono (26/10)", () => {
  const menu = () =>
    C_LEVEL_SPACES.flatMap((space) => [space.href, ...space.items.map((item) => item.href)]);

  it("[item 10] Workflow Studio sai do menu e da Agent Factory e leva ao Sistema", () => {
    // Com o item 14 a Agent Factory também saiu: vai para a visão do Sistema.
    expect(getHiddenWorkspaceRedirect("/agentes/workflows")).toBe("/fluxos");
    expect(menu()).not.toContain("/agentes/workflows");
    expect(readFileSync("src/pages/v11/AgentFactoryV11Page.tsx", "utf8")).not.toContain(
      "/agentes/workflows",
    );
    // A página fica no repositório.
    expect(existsSync("src/pages/v11/WorkflowStudioV11Page.tsx")).toBe(true);
  });
});

describe("telas escondidas por decisão do dono (26/10): Rollout", () => {
  it("[item 11] Rollout e switchboard sai do menu e leva à visão da Empresa", () => {
    expect(getHiddenWorkspaceRedirect("/governanca/rollout")).toBe("/empresa");
    const menu = C_LEVEL_SPACES.flatMap((space) => [space.href, ...space.items.map((i) => i.href)]);
    expect(menu).not.toContain("/governanca/rollout");
    expect(existsSync("src/pages/v11/RolloutGovernanceV11Page.tsx")).toBe(true);
  });
});

describe("telas escondidas por decisão do dono (26/10): Segurança", () => {
  it("[item 12] Segurança sai do menu e leva à visão da Empresa", () => {
    expect(getHiddenWorkspaceRedirect("/governanca/seguranca")).toBe("/empresa");
    const menu = C_LEVEL_SPACES.flatMap((space) => [space.href, ...space.items.map((i) => i.href)]);
    expect(menu).not.toContain("/governanca/seguranca");
    expect(existsSync("src/pages/v11/SecurityControlV11Page.tsx")).toBe(true);
  });
});

describe("item 14: limpeza do menu da Diretoria (esconder)", () => {
  const ESCONDIDAS: Record<string, string> = {
    "/reports/ai": "/dashboard",
    "/financeiro/orcamento": "/financeiro",
    "/financeiro/planejamento": "/financeiro",
    "/financeiro/dividas": "/financeiro",
    "/emails": "/campaigns",
    "/prospecting": "/crm",
    "/appointments": "/crm",
    "/integracoes/dados-publicos": "/integracoes",
    "/agentes/factory": "/fluxos",
    "/agentes/workflows": "/fluxos",
    "/agentes/orquestra": "/fluxos",
    "/ajuste-ia": "/sistema",
    "/connect": "/integracoes",
    "/crm/mobimedical-archive": "/crm",
    "/crm/mobimedical-auth-reconcile": "/crm",
    "/cockpit": "/dashboard",
    "/warmup": "/devices",
    "/devices/plano": "/devices",
    "/produtos/mobimedical/planos": "/produtos/mobimedical",
    "/documentacao": "/sistema/manual?aba=documentacao",
    "/documentacao/:slug": "/sistema/manual?aba=documentacao",
    "/governanca/seguranca": "/empresa",
    "/governanca/rollout": "/empresa",
    "/sistema/live-map": "/sistema",
    "/sistema/design-system": "/sistema",
    "/integracoes/mcp": "/integracoes",
  };
  const menu = () =>
    C_LEVEL_SPACES.flatMap((space) => [space.href, ...space.items.map((item) => item.href)]);

  it("cada tela escondida leva à tela-mãe e sai do menu", () => {
    for (const [path, mae] of Object.entries(ESCONDIDAS)) {
      expect(getHiddenWorkspaceRedirect(path), path).toBe(mae);
      expect(menu(), path).not.toContain(path);
    }
  });

  it("Aquisição fica no menu; Gestão Academy abre por endereço, fora do menu; o BI virou bloco do DRE", () => {
    expect(isHiddenWorkspaceHref("/crm/aquisicao")).toBe(false);
    expect(menu()).toContain("/crm/aquisicao");
    expect(getHiddenWorkspaceRedirect("/gestao/bi")).toBe("/financeiro/dre");
    expect(getHiddenWorkspaceRedirect("/gestao/revendas")).toBe("/gestao/equipe?aba=revendas");
    expect(getHiddenWorkspaceRedirect("/financeiro/gestao")).toBe("/financeiro");
    expect(getHiddenWorkspaceRedirect("/agents")).toBeNull();
    expect(isHiddenWorkspaceHref("/gestao/academy")).toBe(false);
    expect(menu()).not.toContain("/gestao/academy");
  });

  it("as rotas do App.tsx escondidas redirecionam pelo mapa", () => {
    const app = readFileSync("src/App.tsx", "utf8");
    const compact = app.replace(/\s+/g, "");
    for (const path of HIDDEN_APP_ROUTES)
      expect(compact).toContain(
        `path="${path}"element={<Navigateto={HIDDEN_PLACEHOLDER_WORKSPACES["${path}"]}replace/>}`,
      );
  });

  it("o painel antigo /dashboard/operacional fica: é o destino de quem não tem a gestão", () => {
    expect(isHiddenWorkspaceHref("/dashboard/operacional")).toBe(false);
  });
});
