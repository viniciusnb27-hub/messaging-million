import fs from "node:fs";
import path from "node:path";
import { expect, test } from "./network-guard";
import { asDiretoria } from "./diretoria-fixture";

// Telas da Diretoria em 375px (celular) e 1440px (desktop), com dados sintéticos: abrem no
// próprio endereço, mostram o essencial, não têm rolagem lateral e os filtros e atalhos novos
// aparecem. Não certifica dado real nem autenticação real.
test.use({ bypassCSP: true });

const VIEWPORTS = [
  { name: "celular", width: 375, height: 812 },
  { name: "desktop", width: 1440, height: 900 },
];

const SCREENS: Array<{ path: string; heading: RegExp; shows: Array<string | RegExp> }> = [
  {
    path: "/dashboard",
    heading: /Visão geral|Bom dia|Boa tarde|Boa noite/,
    shows: [
      "Receita líquida do mês",
      "Vendas de hoje",
      "A receber",
      "Leads em movimento",
      "Campanhas rodando",
      "Chips conectados",
      "Precisa de atenção",
      /cortesias vencem em até 7 dias/,
      /chip fora do ar/,
      "Funil dos últimos 30 dias",
    ],
  },
  {
    path: "/financeiro/dre",
    heading: /DRE Gerencial/,
    shows: [
      /^Período$/,
      "Os três produtos da EVA",
      "MobiMedical",
      "Em preparação",
      "Retorno por canal",
      "Meta Ads",
      "Sede e revendas",
    ],
  },
  {
    path: "/sistema/saude",
    heading: /Saúde dos sistemas/,
    shows: ["Agendador", "Desconectado"],
  },
  { path: "/gestao/equipe", heading: /Equipe/, shows: ["Pessoas ativas", "Cargos e reporte"] },
  {
    path: "/inbox?aba=historico",
    heading: /^Conversas$/,
    shows: ["Filtrar"],
  },
  { path: "/empresa", heading: /Empresa Sintética/, shows: ["Pessoas ativas", "Áreas da empresa"] },
  {
    path: "/integracoes/anuncios",
    heading: /^Anúncios$/,
    shows: [
      "Meta Ads",
      "Google Ads",
      "Conversões",
      "WhatsApp oficial",
      "Meta 7 dias",
      "R$ 159,90",
      /final a1b2/,
      "Testar conexão",
      "ROI e campanhas",
    ],
  },
  {
    path: "/integracoes",
    heading: /^Integrações$/,
    shows: [
      "Verificar tudo",
      "Asaas",
      "Salvy",
      "Automind",
      "Meta Lead Ads",
      "Base de Leads",
      "Site",
    ],
  },
  {
    path: "/integracoes?i=google-ads",
    heading: /^Google Ads$/,
    shows: ["Conexão", "Limites e custos", "Uso", "Ajustes", "Testar conexão"],
  },
  {
    path: "/integracoes?i=salvy",
    heading: /^Salvy$/,
    shows: ["Conexão", "Limites e custos", "Uso", "Ajustes"],
  },
  {
    path: "/sistema",
    heading: /Sistema EVA/,
    shows: ["Chips conectados", "Chips fora do ar", "Áreas do sistema"],
  },
];

for (const viewport of VIEWPORTS) {
  for (const screen of SCREENS) {
    test(`Diretoria ${screen.path} cabe em ${viewport.width}px (${viewport.name})`, async ({
      page,
    }, testInfo) => {
      test.skip(
        testInfo.project.name !== "desktop-chromium",
        "O tamanho da tela é definido aqui, uma vez.",
      );
      await page.setViewportSize({ width: viewport.width, height: viewport.height });
      const errors: string[] = [];
      page.on("pageerror", (error) => errors.push(`${error.name}: ${error.message}`));
      await asDiretoria(page);
      await page.goto(screen.path);
      await expect(page.locator("main").first()).toBeVisible({ timeout: 30_000 });
      await expect(page.getByRole("heading", { name: screen.heading }).first()).toBeVisible({
        timeout: 15_000,
      });
      for (const text of screen.shows) {
        await expect(page.getByText(text).first(), String(text)).toBeVisible({ timeout: 15_000 });
      }
      await page.waitForLoadState("networkidle", { timeout: 10_000 }).catch(() => undefined);

      // Capturas para conferir o desenho a olho (EVA_DIRETORIA_SHOTS=pasta); no CI não gravam nada.
      const shots = process.env.EVA_DIRETORIA_SHOTS;
      if (shots) {
        fs.mkdirSync(shots, { recursive: true });
        await page.screenshot({
          path: path.join(shots, `${screen.path.replace(/[/?=]/g, "_")}-${viewport.width}.png`),
          fullPage: true,
        });
      }

      const overflow = await page.evaluate(
        () => document.documentElement.scrollWidth - document.documentElement.clientWidth,
      );
      expect(overflow, "rolagem lateral da página").toBeLessThanOrEqual(0);
      // Nenhum cartão ou tabela estoura a largura da janela (tabela dentro de um contêiner com
      // rolagem própria, como a do BI, é o desenho certo e não conta).
      const wide = await page.evaluate(() => {
        const limit = document.documentElement.clientWidth + 1;
        const scrolls = (el: Element) => {
          const style = getComputedStyle(el);
          return ["auto", "scroll", "hidden", "clip"].includes(style.overflowX);
        };
        const contained = (el: Element) => {
          for (
            let parent = el.parentElement;
            parent && parent.tagName !== "MAIN";
            parent = parent.parentElement
          ) {
            if (scrolls(parent) && parent.getBoundingClientRect().right <= limit) return true;
          }
          return false;
        };
        return [...document.querySelectorAll("main *")]
          .filter((el) => el.getBoundingClientRect().right > limit && !contained(el))
          .slice(0, 5)
          .map((el) => `${el.tagName.toLowerCase()}.${String(el.className).slice(0, 60)}`);
      });
      expect(wide, "elementos além da largura").toEqual([]);
      expect(errors).toEqual([]);
    });
  }
}
