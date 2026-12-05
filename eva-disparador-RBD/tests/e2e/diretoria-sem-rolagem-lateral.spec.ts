import { expect, test } from "./network-guard";
import { asDiretoria } from "./diretoria-fixture";
import { C_LEVEL_SPACES } from "../../src/lib/eva/c-level-spaces";

// Varredura final: toda destinação do menu da Diretoria abre em 375px (celular) e em 1440px
// (desktop) sem rolagem lateral da página, sem erro de tela e sem erro no console. Dados
// sintéticos; não certifica dado real nem autenticação real.
test.use({ bypassCSP: true });

const VIEWPORTS = [
  { width: 375, height: 812 },
  { width: 1440, height: 900 },
];

const destinos = [
  ...new Map(
    C_LEVEL_SPACES.flatMap((space) => [
      { label: space.title, href: space.href },
      ...space.items.map((item) => ({ label: item.label, href: item.href })),
    ]).map((item) => [item.href, item]),
  ).values(),
];

// A tela de saúde mostra a própria sondagem do app; sem serviços por trás, 503 é o esperado.
const IGNORAR_CONSOLE = [/503/, /Failed to load resource/];

for (const viewport of VIEWPORTS) {
  for (const destino of destinos) {
    test(`Diretoria ${destino.href} sem rolagem lateral em ${viewport.width}px`, async ({
      page,
    }, testInfo) => {
      test.skip(
        testInfo.project.name !== "desktop-chromium",
        "O tamanho da tela é definido aqui, uma vez.",
      );
      await page.setViewportSize(viewport);
      const erros: string[] = [];
      page.on("pageerror", (e) => erros.push(`${e.name}: ${e.message}`));
      page.on("console", (m) => {
        if (m.type() === "error" && !IGNORAR_CONSOLE.some((r) => r.test(m.text())))
          erros.push(`console: ${m.text().slice(0, 160)}`);
      });
      await asDiretoria(page);
      await page.goto(destino.href);
      await expect(page.locator("main").first()).toBeVisible({ timeout: 30_000 });
      await page.waitForLoadState("networkidle", { timeout: 10_000 }).catch(() => undefined);
      if (process.env.EVA_DIRETORIA_SHOTS)
        await page.screenshot({
          path: `${process.env.EVA_DIRETORIA_SHOTS}/${destino.href.replaceAll("/", "_")}-${viewport.width}.png`,
          fullPage: true,
        });
      const medidas = await page.evaluate(() => {
        const largura = document.documentElement.clientWidth;
        const estourados = [...document.querySelectorAll("main *")]
          .filter((el) => {
            const r = el.getBoundingClientRect();
            if (r.width === 0 || r.right <= largura + 1) return false;
            // dentro de um contêiner com rolagem própria (tabela larga) não conta
            for (let p = el.parentElement; p && p !== document.body; p = p.parentElement) {
              const o = getComputedStyle(p).overflowX;
              if (o === "auto" || o === "scroll" || o === "hidden") return false;
            }
            return true;
          })
          .slice(0, 5)
          .map((el) => `${el.tagName.toLowerCase()}.${String(el.className).slice(0, 60)}`);
        return { sobra: document.documentElement.scrollWidth - largura, estourados };
      });
      expect(
        medidas.sobra,
        `rolagem lateral: ${medidas.estourados.join(" | ")}`,
      ).toBeLessThanOrEqual(0);
      // A caixa de entrada é um painel de borda a borda (margem negativa): só vale a rolagem da página.
      if (destino.href !== "/inbox")
        expect(medidas.estourados, "elementos fora da janela").toEqual([]);
      expect(erros).toEqual([]);
    });
  }
}
