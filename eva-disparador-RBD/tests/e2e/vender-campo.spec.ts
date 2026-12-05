import { expect, test } from "./network-guard";
import {
  asSeller,
  MOTIVO_TELAS_PENDENTES,
  VENDER_TELAS_PRONTAS,
  VIEWPORTS,
} from "./vender-fixture";
import { VENDER_ROUTES } from "../../src/lib/eva/vender/contract";

// (e) Campo: missão do dia, visitas, "Venda na porta" e QR "Fale com a Eva" com o código do vendedor.
test.use({ bypassCSP: true });
test.skip(!VENDER_TELAS_PRONTAS, MOTIVO_TELAS_PENDENTES);

test("Campo mostra missão, visitas, Venda na porta e o QR com o código do vendedor em 375px", async ({
  page,
}, testInfo) => {
  test.skip(
    testInfo.project.name !== "desktop-chromium",
    "O tamanho da tela é definido aqui, uma vez.",
  );
  await page.setViewportSize({ width: VIEWPORTS[0].width, height: VIEWPORTS[0].height });
  await asSeller(page, { venderCampo: true });
  await page.goto(VENDER_ROUTES.field);

  // Missão de hoje: cidade, equipe, meta e check-in.
  await expect(page.getByText("Araucária")).toBeVisible({ timeout: 30_000 });
  await expect(page.getByText("Equipe Campo 1")).toBeVisible();
  await expect(page.getByRole("button", { name: "Estou em campo" })).toBeVisible();

  // Visitas de hoje, com o status em 1 toque.
  await expect(page.getByText("Rua das Flores, 120, Centro")).toBeVisible();
  await expect(page.getByRole("button", { name: "Vendi" }).first()).toBeVisible();

  // Venda na porta abre o fluxo; o QR aponta para o WhatsApp com o código do vendedor.
  await page.getByRole("button", { name: "Venda na porta" }).click();
  const qr = page.getByRole("img", { name: /QR.*Fale com a Eva/i });
  await expect(qr).toBeVisible();
  const destino = await page.getByRole("link", { name: /Fale com a Eva/i }).getAttribute("href");
  expect(destino).toMatch(/^https:\/\/wa\.me\/\d+\?text=/);
  expect(decodeURIComponent(destino ?? "")).toMatch(/\[v:[A-Z0-9]{6}\]/);
});

test("Campo desligado: a rota não aparece sem a flag eva.vender_campo", async ({
  page,
}, testInfo) => {
  test.skip(
    testInfo.project.name !== "desktop-chromium",
    "O tamanho da tela é definido aqui, uma vez.",
  );
  await asSeller(page, { venderCampo: false });
  await page.goto(VENDER_ROUTES.field);
  await expect(page.getByRole("button", { name: "Venda na porta" })).toHaveCount(0);
});
