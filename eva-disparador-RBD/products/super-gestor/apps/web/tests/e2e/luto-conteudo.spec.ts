import { expect, test, type Page } from "@playwright/test";

/**
 * L1 — conteúdo da Cruzeiro do Sul no navegador (modo mock).
 *
 * Complementa tests/e2e/tenant-isolation.spec.ts (Flow), sem repetir as telas
 * que ele já percorre (Início, Clientes, Contratos, Financeiro, Recebíveis,
 * Operações de cobrança, Notificações, Importações, Integrações,
 * Configurações, menu, segunda via e régua). Aqui entram as outras telas da
 * Cruzeiro (Detalhe do cliente, Novo cliente, Telemedicina, Assistência,
 * Equipe, Vendas, Comissões, Produtos, Imóveis, Login, Portal e Onboarding)
 * e os endereços digitados na barra.
 *
 * - Suíte padrão: tenant luto-cruzeiro (perfil cruzeiro).
 * - Celomar: E2E_TENANT=celomar-patrimonio e VITE_TENANT_PROFILE=celomar no
 *   servidor do app.
 *
 * Vazamentos que ainda existem na base ficam em test.fixme, com o motivo.
 * O teste de unidade tests/luto-guard.test.tsx cobre as mesmas regras no jsdom.
 */

const CELOMAR = "celomar-patrimonio";
const isCelomarRun = process.env.E2E_TENANT === CELOMAR;
const profile = (process.env.VITE_TENANT_PROFILE ?? "cruzeiro").trim().toLowerCase();
const isCruzeiroRun = !isCelomarRun && profile === "cruzeiro";

type Forbidden = Array<[string, RegExp]>;

const VEHICLE_OR_CELOMAR: Forbidden = [
  ["Celomar", /celomar/i],
  ["veículo", /ve[ií]culos?/i],
  ["placa", /\bplacas?\b/i],
  ["aluguel semanal", /aluguel semanal/i],
  ["locação de veículo", /loca[çc][ãa]o de ve[ií]culo/i],
  ["motorista", /motoristas?/i],
  ["multa de trânsito", /multa de tr[âa]nsito/i],
  ["RENAVAM", /renavam/i],
  ["modelo de carro", /\b(onix|kwid|argo|hb20)\b/i],
];

const CRUZEIRO_CONTENT: Forbidden = [
  ["Cruzeiro", /cruzeiro/i],
  ["Luto", /\bluto\b/i],
  ["funeral", /funera(l|is)/i],
  ["funerário", /funer[áa]ri[oa]s?/i],
  ["telemedicina", /telemedicina/i],
  ["MobiMedical", /mobimedical/i],
  ["família", /fam[íi]lias?/i],
  ["dependente", /dependentes?/i],
];

function leaks(text: string, forbidden: Forbidden) {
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

async function openPage(page: Page, path: string) {
  await page.goto(path);
  await expect(page.locator("body")).not.toBeEmpty();
  // Espera os dados mock carregarem antes de ler o texto.
  await expect(page.locator('[role="status"][aria-label^="Carregando"]')).toHaveCount(0);
  await expect(page.locator(".skeleton")).toHaveCount(0);
}

async function pageText(page: Page) {
  return `${await page.title()}\n${await page.locator("body").innerText()}`;
}

function pathOf(page: Page) {
  const url = new URL(page.url());
  return `${url.pathname}${url.search}`;
}

test.describe("conteúdo da Cruzeiro do Sul nas telas", () => {
  test.describe("Cruzeiro do Sul (luto-cruzeiro)", () => {
    test.skip(!isCruzeiroRun, "Suíte padrão: tenant luto-cruzeiro, perfil cruzeiro.");

    const ownContent: Array<{ path: string; texts: string[] }> = [
      {
        path: "/clientes/c360-1",
        texts: ["VISÃO 360 DO CLIENTE", "Família Oliveira", "Benefícios"],
      },
      { path: "/clientes/novo", texts: ["Cadastre uma família", "Dependentes"] },
      { path: "/telemedicina", texts: ["Elegibilidade e acesso", "Família Oliveira"] },
      { path: "/assistencia", texts: ["Acionamento do benefício"] },
      { path: "/equipe", texts: ["Equipe comercial"] },
      { path: "/vendas", texts: ["Plano Funerário"] },
      { path: "/comissoes", texts: ["Telemedicina"] },
      { path: "/login", texts: ["Cruzeiro Life — Gestão de Benefícios"] },
      { path: "/portal", texts: ["Plano funerário", "dependentes"] },
      { path: "/onboarding", texts: ["Plano Funerário", "Família"] },
    ];

    for (const target of ownContent) {
      test(`${target.path} mostra o conteúdo da Cruzeiro e nada de veículos`, async ({ page }) => {
        await openPage(page, target.path);
        const text = await pageText(page);
        for (const expected of target.texts) expect(text, target.path).toContain(expected);
        expect(leaks(text, VEHICLE_OR_CELOMAR), target.path).toEqual([]);
      });
    }

    for (const path of [
      "/assistencia-funeraria",
      "/produtos",
      "/patrimonio",
      "/locacoes-imoveis",
    ]) {
      test(`${path} não mostra conteúdo de veículos nem do Celomar`, async ({ page }) => {
        await openPage(page, path);
        expect(leaks(await pageText(page), VEHICLE_OR_CELOMAR), path).toEqual([]);
      });
    }

    for (const path of [
      "/estoque",
      "/vendas-veiculos",
      "/locacoes-veiculos",
      "/despesas-ativos",
      "/operacoes/nova?tipo=vehicle",
      "/operacoes/nova?tipo=vehicle-sale",
    ]) {
      test(`${path} digitado na barra volta ao Início`, async ({ page }) => {
        await openPage(page, path);
        await expect.poll(() => pathOf(page)).toBe("/");
        expect(leaks(await pageText(page), VEHICLE_OR_CELOMAR), path).toEqual([]);
      });
    }

    // Vazamento da demonstração: modelos de documentos e fluxos fictícios são os
    // mesmos para todos e trazem "Venda parcelada de veículo" (supergestor-data.ts).
    for (const path of ["/modelos-documentos", "/workflows"]) {
      test(`${path} não mostra modelos ou fluxos de veículos`, async ({ page }) => {
        test.fixme(true, "Dados fictícios compartilhados com veículos (L22).");
        await openPage(page, path);
        expect(leaks(await pageText(page), VEHICLE_OR_CELOMAR), path).toEqual([]);
      });
    }
  });

  test.describe("Celomar (celomar-patrimonio)", () => {
    test.skip(
      !isCelomarRun,
      `Defina E2E_TENANT=${CELOMAR} e VITE_TENANT_PROFILE=celomar no servidor do app.`,
    );

    for (const path of [
      "/telemedicina",
      "/assistencia",
      "/assistencia-funeraria",
      "/locacoes-imoveis",
    ]) {
      test(`${path} digitado na barra volta ao Início`, async ({ page }) => {
        await openPage(page, path);
        await expect.poll(() => pathOf(page)).toBe("/");
        expect(leaks(await pageText(page), CRUZEIRO_CONTENT), path).toEqual([]);
      });
    }

    for (const path of [
      "/clientes/novo",
      "/estoque",
      "/vendas-veiculos",
      "/locacoes-veiculos",
      "/despesas-ativos",
      "/login",
      "/portal",
    ]) {
      test(`${path} não mostra conteúdo da Cruzeiro`, async ({ page }) => {
        await openPage(page, path);
        expect(leaks(await pageText(page), CRUZEIRO_CONTENT), path).toEqual([]);
      });
    }

    // Vazamentos pela URL: rotas sem RequireModules (/vendas, /comissoes,
    // /equipe), catálogo funerário por dependência de módulo (/produtos),
    // modelos fictícios compartilhados (/modelos-documentos) e onboarding
    // público sem conferir o módulo (/onboarding).
    for (const path of [
      "/vendas",
      "/comissoes",
      "/equipe",
      "/produtos",
      "/modelos-documentos",
      "/onboarding",
    ]) {
      test(`${path} não mostra conteúdo da Cruzeiro`, async ({ page }) => {
        test.fixme(true, "Vazamento conhecido na base 1ebbd91f (L22).");
        await openPage(page, path);
        expect(leaks(await pageText(page), CRUZEIRO_CONTENT), path).toEqual([]);
      });
    }
  });
});
