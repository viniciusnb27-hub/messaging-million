import { expect, test } from "./network-guard";
import {
  asSeller,
  MOTIVO_TELAS_PENDENTES,
  VENDER_ROUTES_SCAN,
  VENDER_TELAS_PRONTAS,
  VIEWPORTS,
} from "./vender-fixture";

test.use({ bypassCSP: true });
test.skip(!VENDER_TELAS_PRONTAS, MOTIVO_TELAS_PENDENTES);

// (f) Flag eva.vender_v1 desligada: o vendedor continua nas telas de hoje.
test("com eva.vender_v1 desligada, Meu Dia continua sendo a tela do vendedor", async ({
  page,
}, testInfo) => {
  test.skip(
    testInfo.project.name !== "desktop-chromium",
    "O tamanho da tela é definido aqui, uma vez.",
  );
  await asSeller(page, { venderV1: false });
  await page.goto("/crm/meu-dia");
  await expect(page).toHaveURL(/\/crm\/meu-dia/);
  await expect(page.locator("main").first()).toBeVisible({ timeout: 30_000 });
  await expect(page.locator("[data-seller-shell]")).toHaveCount(0);

  // A rota nova não abre o modo vendedor sem a flag.
  await page.goto("/vender");
  await expect(page.locator("[data-seller-shell]")).toHaveCount(0);
});

// (g) Nenhuma rota /vender/* rola para o lado no celular (375 px); no desktop também confere.
const IGNORAR_CONSOLE = [/Failed to load resource/];

for (const viewport of VIEWPORTS) {
  for (const rota of VENDER_ROUTES_SCAN) {
    test(`${rota} sem rolagem lateral em ${viewport.width}px`, async ({ page }, testInfo) => {
      test.skip(
        testInfo.project.name !== "desktop-chromium",
        "O tamanho da tela é definido aqui, uma vez.",
      );
      await page.setViewportSize({ width: viewport.width, height: viewport.height });
      const erros: string[] = [];
      page.on("pageerror", (e) => erros.push(`${e.name}: ${e.message}`));
      page.on("console", (m) => {
        if (m.type() === "error" && !IGNORAR_CONSOLE.some((r) => r.test(m.text())))
          erros.push(`console: ${m.text().slice(0, 160)}`);
      });
      await asSeller(page, { venderCampo: true });
      await page.goto(rota);
      await expect(page.locator("main").first()).toBeVisible({ timeout: 30_000 });
      await page.waitForLoadState("networkidle", { timeout: 10_000 }).catch(() => undefined);
      const medidas = await page.evaluate(() => {
        const largura = document.documentElement.clientWidth;
        const estourados = [...document.querySelectorAll("main *")]
          .filter((el) => {
            const r = el.getBoundingClientRect();
            if (r.width === 0 || r.right <= largura + 1) return false;
            // dentro de um contêiner com rolagem própria (tabela larga, fila) não conta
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
      expect(medidas.estourados, "elementos fora da janela").toEqual([]);
      expect(erros).toEqual([]);
    });
  }
}
