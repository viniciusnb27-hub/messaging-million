// @vitest-environment jsdom
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { act, useEffect } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter, useLocation } from "react-router-dom";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { App } from "../src/App";
import { AuthProvider } from "../src/auth/AuthProvider";
import { TenantRuntimeProvider } from "../src/config/TenantRuntime";

/**
 * L1 — guarda da Cruzeiro do Sul nas telas (modo demonstração, app inteiro).
 *
 * Regra do dono: o conteúdo da Cruzeiro (planos funerários, telemedicina,
 * famílias e dependentes) continua aparecendo para a Luto e só para ela; o de
 * veículos só para quem tem vehicle_sales/vehicle_rentals (Celomar); o padrão
 * fica neutro.
 *
 * Complementa tests/e2e/tenant-isolation.spec.ts (Flow), que roda no navegador
 * e passa por Início, Clientes, Contratos, Financeiro, Recebíveis, Operações de
 * cobrança, Notificações, Importações, Integrações, Configurações, menu, segunda
 * via e prévia da régua. Este arquivo roda em todo `pnpm test` (sem servidor nem
 * Playwright), confere o conteúdo próprio da Cruzeiro tela a tela e cobre o que
 * o e2e não cobre: Detalhe do cliente, Novo cliente, Telemedicina, Assistência,
 * Equipe, Vendas, Comissões, Produtos, Imóveis, Documentos, Fluxos, Login,
 * Portal, Onboarding, as rotas digitadas na barra de endereço e o padrão neutro.
 *
 * Vazamentos que ainda existem na base estão em `it.skip`, com o motivo no
 * comentário. Quando a correção entrar, basta trocar `it.skip` por `it`.
 */

(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;

type Profile = "cruzeiro" | "celomar" | "flow";
type Forbidden = Array<[string, RegExp]>;

/** Veículos e Celomar: nada disso pode aparecer para a Cruzeiro do Sul. */
const VEHICLE_OR_CELOMAR: Forbidden = [
  ["Celomar", /celomar/i],
  ["veículo", /ve[ií]culos?/i],
  ["placa", /\bplacas?\b/i],
  ["aluguel semanal", /aluguel semanal/i],
  ["parcelas de venda", /parcelas de venda/i],
  ["locação de veículo", /loca[çc][ãa]o de ve[ií]culo/i],
  ["motorista", /motoristas?/i],
  ["multa de trânsito", /multa de tr[âa]nsito/i],
  ["RENAVAM", /renavam/i],
  ["modelo de carro", /\b(onix|kwid|argo|hb20)\b/i],
];

/** Conteúdo da Cruzeiro do Sul: nada disso pode aparecer para o Celomar. */
const CRUZEIRO_CONTENT: Forbidden = [
  ["Cruzeiro", /cruzeiro/i],
  ["Luto", /\bluto\b/i],
  ["funeral", /funera(l|is)/i],
  ["funerário", /funer[áa]ri[oa]s?/i],
  ["telemedicina", /telemedicina/i],
  ["MobiMedical", /mobimedical/i],
  ["família", /fam[íi]lias?/i],
  ["dependente", /dependentes?/i],
  ["óbito", /[óo]bitos?/i],
];

/** Nomes dos clientes: o padrão neutro não cita nenhum deles. */
const CLIENT_NAMES: Forbidden = [
  ["Cruzeiro", /cruzeiro/i],
  ["Luto", /\bluto\b/i],
  ["Celomar", /celomar/i],
];

/**
 * Padrão neutro (EVA Flow): sem nome de cliente nem texto de veículos. Fica de
 * fora "parcelas de venda": no genérico o texto é "parcelas de vendas e
 * locações", que vale para qualquer negócio.
 */
const CLIENT_NAMES_OR_VEHICLES: Forbidden = [
  ...CLIENT_NAMES,
  ...VEHICLE_OR_CELOMAR.filter(([label]) => label !== "Celomar" && label !== "parcelas de venda"),
];

let root: Root | undefined;
let container: HTMLDivElement | undefined;
let currentPath = "";

function LocationProbe() {
  const location = useLocation();
  useEffect(() => {
    currentPath = `${location.pathname}${location.search}`;
  }, [location]);
  return null;
}

/** Texto visível (com espaço entre elementos), atributos de leitura e título da aba. */
function screenText(): string {
  if (!container) return "";
  const parts: string[] = [document.title];
  const walker = document.createTreeWalker(container, NodeFilter.SHOW_TEXT);
  for (let node = walker.nextNode(); node; node = walker.nextNode()) {
    const value = node.textContent?.trim();
    if (value) parts.push(value);
  }
  for (const element of container.querySelectorAll("[aria-label], [title], [placeholder], [alt]")) {
    for (const attribute of ["aria-label", "title", "placeholder", "alt"]) {
      const value = element.getAttribute(attribute)?.trim();
      if (value) parts.push(value);
    }
  }
  return parts.join(" \n");
}

function isLoading(): boolean {
  const main = container?.querySelector("main");
  if (!main) return !container?.querySelector(".public-page, .portal-page, form, h1, h2");
  return Boolean(
    main.querySelector('[role="status"][aria-label^="Carregando"]') ||
    main.querySelector(".skeleton"),
  );
}

/** Espera os dados mock carregarem e a tela parar de mudar. */
async function settle() {
  let previous = "";
  for (let attempt = 0; attempt < 80; attempt += 1) {
    await act(async () => {
      await new Promise((resolve) => setTimeout(resolve, 25));
    });
    const text = screenText();
    if (!isLoading() && text === previous) return;
    previous = text;
  }
}

async function renderApp(profile: Profile, path: string) {
  vi.stubEnv("VITE_TENANT_PROFILE", profile);
  vi.stubEnv("VITE_TENANT_RUNTIME_URL", "");
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  container = document.createElement("div");
  document.body.append(container);
  root = createRoot(container);
  await act(async () => {
    root?.render(
      <QueryClientProvider client={client}>
        <MemoryRouter initialEntries={[path]}>
          <LocationProbe />
          <TenantRuntimeProvider>
            <AuthProvider>
              <App />
            </AuthProvider>
          </TenantRuntimeProvider>
        </MemoryRouter>
      </QueryClientProvider>,
    );
  });
  await settle();
}

async function openAllMenuGroups(): Promise<HTMLElement> {
  const nav = container?.querySelector<HTMLElement>('nav[aria-label="Navegação principal"]');
  if (!nav) throw new Error("Menu lateral não encontrado");
  for (const toggle of nav.querySelectorAll<HTMLButtonElement>('button[aria-expanded="false"]')) {
    await act(async () => {
      toggle.click();
    });
  }
  expect(nav.querySelectorAll('button[aria-expanded="false"]')).toHaveLength(0);
  return nav;
}

function menuLabels(nav: HTMLElement): string[] {
  return [...nav.querySelectorAll("a")].map((link) => link.textContent?.trim() ?? "");
}

function leaks(text: string, forbidden: Forbidden): string[] {
  return forbidden
    .map(([label, pattern]) => {
      const match = text.match(pattern);
      if (!match || match.index === undefined) return undefined;
      const start = Math.max(0, match.index - 60);
      const excerpt = text.slice(start, match.index + match[0].length + 60).replace(/\s+/g, " ");
      return `"${label}" em: …${excerpt}…`;
    })
    .filter((item): item is string => Boolean(item));
}

function columnHeaders(): string[] {
  return [...(container?.querySelectorAll("th") ?? [])].map((th) => th.textContent?.trim() ?? "");
}

beforeEach(() => {
  try {
    window.localStorage.clear();
    window.sessionStorage.clear();
  } catch {
    // jsdom sem storage: as telas funcionam do mesmo jeito.
  }
  currentPath = "";
});

afterEach(async () => {
  await act(async () => root?.unmount());
  root = undefined;
  container?.remove();
  container = undefined;
  vi.unstubAllEnvs();
});

// ---------------------------------------------------------------------------
// Cruzeiro do Sul (luto-cruzeiro, perfil cruzeiro)
// ---------------------------------------------------------------------------

describe("Cruzeiro do Sul (luto-cruzeiro): conteúdo da Cruzeiro continua", () => {
  it("menu tem Telemedicina, Assistência e a gestão comercial, sem itens de veículos", async () => {
    await renderApp("cruzeiro", "/");
    const labels = menuLabels(await openAllMenuGroups());
    for (const label of [
      "Início",
      "Telemedicina",
      "Assistência",
      "Equipe comercial",
      "Contratos",
      "Vendas",
      "Financeiro",
      "Comissões",
      "Notificações",
      "Importações",
      "Integrações",
      "Configurações",
    ]) {
      expect(labels, label).toContain(label);
    }
    for (const label of [
      "Estoque",
      "Venda de veículos",
      "Locação de veículos",
      "Operações de cobrança",
      "Despesas dos ativos",
      "Régua de cobrança",
    ]) {
      expect(labels, label).not.toContain(label);
    }
  });

  it("Início abre o painel de planos da Cruzeiro Life", async () => {
    await renderApp("cruzeiro", "/");
    const text = screenText();
    expect(text).toContain("CRUZEIRO LIFE");
    expect(text).toContain("Cadastrar cliente");
    expect(text).toContain("Vendedores ativos");
    expect(text).toContain("Abrir telemedicina");
    expect(text).not.toContain("OPERAÇÃO DE VEÍCULOS");
  });

  it("Clientes mostram a base de famílias com colunas de Funeral e Telemedicina", async () => {
    await renderApp("cruzeiro", "/clientes");
    const text = screenText();
    expect(text).toContain("Base de famílias e clientes");
    expect(text).toContain("Família Oliveira");
    const headers = columnHeaders();
    expect(headers).toContain("Família");
    expect(headers).toContain("Funeral");
    expect(headers).toContain("Telemedicina");
  });

  it("Detalhe do cliente abre a família na visão 360 com benefícios", async () => {
    await renderApp("cruzeiro", "/clientes/c360-1");
    const text = screenText();
    expect(text).toContain("VISÃO 360 DO CLIENTE");
    expect(text).toContain("Família Oliveira");
    expect(text).toContain("Benefícios");
  });

  // Pendência conhecida (não é vazamento): a lista usa o id da família
  // (households) e a visão 360 procura pelo id da conta (customer_accounts).
  // Clicar em "Família Oliveira" abre "Cliente não encontrado". Correção na L22.
  it.skip("clicar na família da lista abre a visão 360 dela", async () => {
    await renderApp("cruzeiro", "/clientes");
    const link = [...(container?.querySelectorAll("a") ?? [])].find((anchor) =>
      anchor.textContent?.startsWith("Família Oliveira"),
    );
    expect(link).toBeDefined();
    await act(async () => root?.unmount());
    container?.remove();
    await renderApp("cruzeiro", link?.getAttribute("href") ?? "/clientes");
    expect(screenText()).toContain("Família Oliveira");
    expect(screenText()).not.toContain("Cliente não encontrado");
  });

  it("Novo cliente cadastra a família com dependentes", async () => {
    await renderApp("cruzeiro", "/clientes/novo");
    const text = screenText();
    expect(text).toContain("Cadastre uma família");
    expect(text).toContain("Dependentes");
  });

  it("Contratos mostram plano funerário e telemedicina", async () => {
    await renderApp("cruzeiro", "/contratos");
    const text = screenText();
    expect(text).toContain("documentos do Cruzeiro Life");
    expect(text).toContain("Plano funerário");
    expect(text).toContain("Telemedicina");
  });

  it("Financeiro mostra as faturas de Funeral e Telemedicina", async () => {
    await renderApp("cruzeiro", "/financeiro");
    const text = screenText();
    expect(text).toContain("Faturas e cobranças");
    expect(text).toContain("Funeral + Telemedicina");
  });

  it("Configurações listam Telemedicina e Assistência entre os módulos, sem veículos", async () => {
    await renderApp("cruzeiro", "/configuracoes");
    const text = screenText();
    expect(text).toContain("Módulos habilitados");
    expect(text).toContain("Telemedicina");
    expect(text).toContain("Assistência");
    expect(text).not.toContain("Venda de veículos");
    expect(text).not.toContain("Locação de veículos");
  });

  it("Integrações mostram a MobiMedical da telemedicina", async () => {
    await renderApp("cruzeiro", "/integracoes");
    expect(screenText()).toContain("MobiMedical");
  });

  // H31: com o módulo funerário a régua é a das mensalidades do plano.
  it("Notificações mostram a régua das mensalidades do plano", async () => {
    await renderApp("cruzeiro", "/notificacoes");
    const text = screenText();
    expect(text).toContain("Régua de cobrança");
    expect(text).toContain("mensalidades do plano da família");
    expect(text).toContain("Mensalidades do plano");
    expect(text).not.toMatch(/parcelas? |cobranças semanais/i);
  });

  it("Importações não mostram o importador do Celomar", async () => {
    await renderApp("cruzeiro", "/importacoes");
    const text = screenText();
    expect(text).toContain("Perfis de importação");
    expect(text).not.toContain("Importação Celomar");
  });

  it("Telemedicina lista os beneficiários das famílias", async () => {
    await renderApp("cruzeiro", "/telemedicina");
    const text = screenText();
    expect(currentPath).toBe("/telemedicina");
    expect(text).toContain("Elegibilidade e acesso");
    expect(text).toContain("Beneficiários");
    expect(text).toContain("Família Oliveira");
  });

  it("Assistência funerária abre pela rota", async () => {
    await renderApp("cruzeiro", "/assistencia");
    expect(currentPath).toBe("/assistencia");
    expect(screenText()).toContain("Assistência funerária");
    expect(screenText()).toContain("Acionamento do benefício");
  });

  // J3: telas da empresa de planos abrem para a Cruzeiro. Na demonstração não
  // gravam nada (só com o banco conectado).
  for (const path of [
    "/comissoes",
    "/configuracoes/regras-do-plano",
    "/configuracoes/assistencia",
  ]) {
    it(`${path} abre pela rota`, async () => {
      await renderApp("cruzeiro", path);
      expect(currentPath).toBe(path);
    });
  }

  it("Regras do plano e Etapas da assistência avisam que a demonstração não grava", async () => {
    await renderApp("cruzeiro", "/configuracoes/regras-do-plano");
    expect(screenText()).toContain("Disponível com o banco conectado");
    await act(async () => root?.unmount());
    container?.remove();
    await renderApp("cruzeiro", "/configuracoes/assistencia");
    expect(screenText()).toContain("Disponível com o banco conectado");
  });

  it("Login fala de gestão de benefícios", async () => {
    await renderApp("cruzeiro", "/login");
    const text = screenText();
    expect(text).toContain("Cruzeiro Life — Gestão de Benefícios");
    expect(text).toContain("benefícios");
  });

  it("Portal do cliente mostra o plano funerário com dependentes", async () => {
    await renderApp("cruzeiro", "/portal");
    const text = screenText();
    expect(text).toContain("Plano funerário");
    expect(text).toContain("dependentes");
  });

  it("Onboarding público oferece plano funerário e telemedicina para a família", async () => {
    await renderApp("cruzeiro", "/onboarding");
    const text = screenText();
    expect(text).toContain("Plano Funerário");
    expect(text).toContain("Telemedicina");
    expect(text).toContain("Família");
  });
});

describe("Cruzeiro do Sul (luto-cruzeiro): sem veículos nem Celomar", () => {
  const pages = [
    "/",
    "/clientes",
    "/clientes/c360-1",
    "/clientes/novo",
    "/contratos",
    "/financeiro",
    "/recebiveis",
    "/configuracoes",
    "/integracoes",
    "/notificacoes",
    "/importacoes",
    "/telemedicina",
    "/assistencia",
    "/assistencia-funeraria",
    "/equipe",
    "/vendas",
    "/comissoes",
    "/produtos",
    "/patrimonio",
    "/locacoes-imoveis",
    "/operacoes/nova?tipo=property-lease",
    "/fabrica-produto",
    "/configuracoes/regras-do-plano",
    "/configuracoes/assistencia",
    "/login",
    "/portal",
    "/onboarding",
    "/segunda-via",
  ];

  for (const path of pages) {
    it(`${path} não mostra conteúdo de veículos nem do Celomar`, async () => {
      await renderApp("cruzeiro", path);
      expect(leaks(screenText(), VEHICLE_OR_CELOMAR), path).toEqual([]);
    });
  }

  // VAZAMENTO (base 1ebbd91f, só na demonstração): os dados fictícios de
  // Modelos de documentos e de Fluxos de trabalho são os mesmos para todos os
  // tenants e trazem "Venda parcelada de veículo" e "Venda de veículo"
  // (apps/web/src/data/supergestor-data.ts: useDocumentTemplates e
  // useWorkflowQueue). A Cruzeiro tem document_builder e workflow_engine, então
  // vê esses textos. Correção: dados de demonstração por perfil (L22).
  for (const path of ["/modelos-documentos", "/workflows"]) {
    it.skip(`${path} não mostra modelos ou fluxos de veículos (hoje mostra)`, async () => {
      await renderApp("cruzeiro", path);
      expect(leaks(screenText(), VEHICLE_OR_CELOMAR), path).toEqual([]);
    });
  }

  it("menu com todos os grupos abertos não mostra conteúdo de veículos nem do Celomar", async () => {
    await renderApp("cruzeiro", "/");
    const nav = await openAllMenuGroups();
    expect(leaks(nav.textContent ?? "", VEHICLE_OR_CELOMAR)).toEqual([]);
  });

  // Telas de veículos digitadas na barra de endereço voltam ao Início.
  const vehicleRoutes = [
    "/estoque",
    "/vendas-veiculos",
    "/locacoes-veiculos",
    "/locacoes-veiculos/LOC-V-000030",
    "/despesas-ativos",
    "/cobrancas/operacoes",
    "/operacoes/nova?tipo=vehicle",
    "/operacoes/nova?tipo=vehicle-sale",
    "/operacoes/nova?tipo=vehicle-rental",
    "/operacoes/nova?tipo=expense",
  ];
  for (const path of vehicleRoutes) {
    it(`${path} pela URL volta ao Início`, async () => {
      await renderApp("cruzeiro", path);
      expect(currentPath).toBe("/");
      expect(screenText()).toContain("CRUZEIRO LIFE");
      expect(leaks(screenText(), VEHICLE_OR_CELOMAR), path).toEqual([]);
    });
  }
});

// ---------------------------------------------------------------------------
// Celomar (celomar-patrimonio, perfil celomar)
// ---------------------------------------------------------------------------

describe("Celomar (celomar-patrimonio): conteúdo de veículos continua", () => {
  it("Início é o painel da operação de veículos e o menu tem estoque e cobranças", async () => {
    await renderApp("celomar", "/");
    expect(screenText()).toContain("OPERAÇÃO DE VEÍCULOS");
    const labels = menuLabels(await openAllMenuGroups());
    for (const label of ["Estoque", "Operações de cobrança", "Régua de cobrança", "Recebíveis"]) {
      expect(labels, label).toContain(label);
    }
    for (const label of ["Telemedicina", "Assistência", "Equipe comercial", "Comissões"]) {
      expect(labels, label).not.toContain(label);
    }
  });

  it("Clientes mostram a carteira de compradores e locatários", async () => {
    await renderApp("celomar", "/clientes");
    const text = screenText();
    expect(text).toContain("Carteira de clientes");
    expect(text).toContain("Comprador de veículo");
  });
});

describe("Celomar (celomar-patrimonio): sem conteúdo da Cruzeiro", () => {
  const pages = [
    "/",
    "/clientes",
    "/clientes/novo",
    "/contratos",
    "/financeiro",
    "/recebiveis",
    "/cobrancas/operacoes",
    "/configuracoes",
    "/integracoes",
    "/notificacoes",
    "/importacoes",
    "/estoque",
    "/vendas-veiculos",
    "/locacoes-veiculos",
    "/despesas-ativos",
    "/patrimonio",
    "/operacoes/nova?tipo=vehicle-sale",
    "/login",
    "/portal",
    "/segunda-via",
  ];

  for (const path of pages) {
    it(`${path} não mostra conteúdo da Cruzeiro`, async () => {
      await renderApp("celomar", path);
      expect(leaks(screenText(), CRUZEIRO_CONTENT), path).toEqual([]);
    });
  }

  it("menu com todos os grupos abertos não mostra conteúdo da Cruzeiro", async () => {
    await renderApp("celomar", "/");
    const nav = await openAllMenuGroups();
    expect(leaks(nav.textContent ?? "", CRUZEIRO_CONTENT)).toEqual([]);
  });

  // Telas da Cruzeiro digitadas na barra de endereço voltam ao Início.
  const cruzeiroRoutes = [
    "/telemedicina",
    "/assistencia",
    "/assistencia-funeraria",
    "/locacoes-imoveis",
    "/workflows",
    "/contratos-software",
    "/operacoes/nova?tipo=property-lease",
    // J3: comissões, regras do plano e etapas da assistência.
    "/comissoes",
    "/configuracoes/regras-do-plano",
    "/configuracoes/assistencia",
  ];
  for (const path of cruzeiroRoutes) {
    it(`${path} pela URL volta ao Início`, async () => {
      await renderApp("celomar", path);
      expect(currentPath).toBe("/");
      expect(screenText()).toContain("OPERAÇÃO DE VEÍCULOS");
    });
  }

  // VAZAMENTO (base 1ebbd91f): /vendas e /equipe não têm RequireModules em
  // App.tsx. O Celomar não tem os módulos sales nem sellers, mas abre as telas
  // pela URL e vê "O Cruzeiro Life conduz a contratação", "Combo Funeral +
  // Saúde" e "Plano Funerário". Correção: gate por módulo nas rotas (L22).
  // /comissoes foi corrigida na J3 (só empresa de planos) e está acima.
  for (const path of ["/vendas", "/equipe"]) {
    it.skip(`${path} pela URL volta ao Início (hoje abre a tela da Cruzeiro)`, async () => {
      await renderApp("celomar", path);
      expect(currentPath).toBe("/");
      expect(leaks(screenText(), CRUZEIRO_CONTENT), path).toEqual([]);
    });
  }

  // VAZAMENTO (base 1ebbd91f): /produtos exige só o módulo catalog, que o
  // Celomar recebe como dependência de contracts (packages/tenant-config,
  // MODULE_DEPENDENCIES). A tela mostra o catálogo do plano funerário e a
  // Telemedicina MobiMedical. O menu esconde, mas a URL abre. Correção: rota
  // só para catalog contratado ou fora do layout de veículos (L22).
  it.skip("/produtos não mostra o catálogo funerário (hoje mostra)", async () => {
    await renderApp("celomar", "/produtos");
    expect(leaks(screenText(), CRUZEIRO_CONTENT)).toEqual([]);
  });

  // VAZAMENTO (base 1ebbd91f, só na demonstração): os modelos fictícios de
  // documentos são os mesmos para todos e incluem "Termo funerário".
  it.skip("/modelos-documentos não mostra o termo funerário (hoje mostra)", async () => {
    await renderApp("celomar", "/modelos-documentos");
    expect(leaks(screenText(), CRUZEIRO_CONTENT)).toEqual([]);
  });

  // VAZAMENTO (base 1ebbd91f): /onboarding é pública e não confere o módulo
  // public_onboarding (o Celomar não tem). A tela oferece Plano Funerário,
  // Telemedicina MobiMedical e o passo "Família".
  it.skip("/onboarding não oferece plano funerário (hoje oferece)", async () => {
    await renderApp("celomar", "/onboarding");
    expect(leaks(screenText(), CRUZEIRO_CONTENT)).toEqual([]);
  });

  // VAZAMENTO (base 1ebbd91f): a visão 360 (Customer360Page) é igual para
  // todos e traz as abas "Pessoas" e "Benefícios", as linhas "Acesso: não
  // determina benefício" e "Benefício" e "Responsável: Vendedor…", que são
  // conceitos do plano da Cruzeiro. É a tela que abre ao clicar num cliente
  // no Início do Celomar.
  it.skip("Detalhe do cliente não fala de benefício nem de vendedor (hoje fala)", async () => {
    await renderApp("celomar", "/clientes/c360-2");
    const text = screenText();
    expect(text).toContain("VISÃO 360 DO CLIENTE");
    expect(text).not.toMatch(/benef[íi]cios?/i);
    expect(text).not.toMatch(/vendedor/i);
  });
});

// ---------------------------------------------------------------------------
// Padrão neutro (EVA Flow: só property_leases, sem veículos nem funeral)
// ---------------------------------------------------------------------------

describe("padrão neutro (eva-flow): sem nome de cliente nem veículos", () => {
  const pages = [
    "/contratos",
    "/financeiro",
    "/recebiveis",
    "/configuracoes",
    "/integracoes",
    "/patrimonio",
    "/locacoes-imoveis",
    "/login",
    "/portal",
  ];

  for (const path of pages) {
    it(`${path} não mostra Cruzeiro, Luto, Celomar nem veículos`, async () => {
      await renderApp("flow", path);
      expect(leaks(screenText(), CLIENT_NAMES_OR_VEHICLES), path).toEqual([]);
    });
  }

  // J3: telas da empresa de planos não abrem no padrão neutro.
  for (const path of [
    "/comissoes",
    "/configuracoes/regras-do-plano",
    "/configuracoes/assistencia",
  ]) {
    it(`${path} pela URL volta ao Início`, async () => {
      await renderApp("flow", path);
      expect(currentPath).toBe("/");
      expect(leaks(screenText(), CLIENT_NAMES)).toEqual([]);
    });
  }

  // O Início da EVA Flow é o catálogo de módulos: planos funerários,
  // telemedicina e venda e locação de veículos aparecem como opcionais. Aqui
  // vale só não citar cliente nem abrir o painel de um deles.
  it("Início é o catálogo da EVA Flow, sem painel nem nome de cliente", async () => {
    await renderApp("flow", "/");
    const text = screenText();
    expect(leaks(text, CLIENT_NAMES)).toEqual([]);
    expect(text).not.toContain("CRUZEIRO LIFE");
    expect(text).not.toContain("OPERAÇÃO DE VEÍCULOS");
  });

  // VAZAMENTO no padrão neutro (base 1ebbd91f): a carteira genérica e o
  // cadastro de contraparte usam o texto do Celomar ("Cadastre o primeiro
  // comprador ou motorista para registrar vendas e locações" e "Comprador,
  // locatário ou motorista"), em PortfolioCustomers.tsx e CounterpartyForm.tsx.
  for (const path of ["/clientes", "/clientes/novo"]) {
    it.skip(`${path} não fala de motorista (hoje fala)`, async () => {
      await renderApp("flow", path);
      expect(leaks(screenText(), CLIENT_NAMES_OR_VEHICLES), path).toEqual([]);
    });
  }
});
