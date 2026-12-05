import { expect, test, type Page } from "@playwright/test";
import { alvo } from "./alvo";

// Matriz de entrada em HOMOLOGAÇÃO (projeto tvgxoxlpdpwxbndlncdy; crm-homolog e paciente-homolog).
// Só contas de TESTE do seed scripts/homolog (*@eva-homolog.test). A senha vem de
// EVA_MATRIZ_SENHA_HOMOLOG e nunca é impressa. Não dispara OTP, não erra PIN de propósito e não
// cria conta: os casos do paciente só provam as recusas feitas na própria tela.
// Roda só com EVA_MATRIZ_ALVO=homolog (playwright.matriz.config.ts).
test.skip(alvo.modo !== "homolog", "Caso real: só roda com EVA_MATRIZ_ALVO=homolog.");

const SENHA = process.env.EVA_MATRIZ_SENHA_HOMOLOG ?? "";
// Prefixo opcional das contas (ex.: "matriz." para contas de teste próprias com senha conhecida).
const PREFIXO = process.env.EVA_MATRIZ_PREFIXO_CONTA ?? "";
const CRM = alvo.baseUrl;
// O portal do paciente só tem endereço próprio quando EVA_MATRIZ_PACIENTE_URL aponta para ele.
const PACIENTE = process.env.EVA_MATRIZ_PACIENTE_URL ?? "";

const caminho = (page: Page) => new URL(page.url()).pathname;
async function entrar(page: Page, email: string) {
  await origemOficialNasEdges(page);
  await page.goto(`${CRM}/login`);
  await page.getByLabel("E-mail, CPF ou CNPJ").fill(email);
  await page.getByLabel("Senha").fill(SENHA);
  await page.getByRole("button", { name: "Entrar" }).click();
  await expect.poll(() => caminho(page), { timeout: 45_000 }).not.toBe("/login");
}
/**
 * As Edge Functions de homologação só aceitam a origem de crm-homolog. Quando o app roda em
 * loopback contra o Supabase de homologação, o pedido às Edges sai com a origem oficial e a
 * resposta volta com o CORS da página local. Só /functions/v1/ é tocado.
 */
async function origemOficialNasEdges(page: Page) {
  const oficial = "https://crm-homolog.yattatecnologia.com";
  const local = new URL(alvo.baseUrl).origin;
  if (local === oficial) return;
  const cors = {
    "access-control-allow-origin": local,
    "access-control-allow-headers": "authorization, apikey, content-type, x-client-info",
    "access-control-allow-methods": "GET, POST, OPTIONS",
    vary: "Origin",
  };
  await page.route("**/functions/v1/**", async (route) => {
    const request = route.request();
    if (request.method() === "OPTIONS") return route.fulfill({ status: 204, headers: cors });
    const response = await route.fetch({ headers: { ...request.headers(), origin: oficial } });
    return route.fulfill({ response, headers: { ...response.headers(), ...cors } });
  });
}

function vigiar(page: Page) {
  const erros: string[] = [];
  page.on("pageerror", (e) => erros.push(`${e.name}: ${e.message}`));
  return erros;
}

test.describe("[EQP-6x] Equipe em homologação, com as contas do seed", () => {
  test.skip(!SENHA, "Falta EVA_MATRIZ_SENHA_HOMOLOG.");

  test("[EQP-60] Diretoria (c_level) entra e abre a tela de administração", async ({ page }) => {
    const erros = vigiar(page);
    await entrar(page, `${PREFIXO}clevel@eva-homolog.test`);
    await page.goto(`${CRM}/admin/users`);
    await expect.poll(() => caminho(page), { timeout: 30_000 }).toBe("/admin/users");
    expect(erros).toEqual([]);
  });

  test("[EQP-61] supervisor entra e a URL de campanhas volta para a supervisão", async ({
    page,
  }) => {
    await entrar(page, `${PREFIXO}supervisor@eva-homolog.test`);
    await page.goto(`${CRM}/campaigns`);
    await expect.poll(() => caminho(page), { timeout: 30_000 }).toMatch(/^\/supervisao/);
  });

  test("[EQP-62] vendedor entra e telas de gestão voltam para o Meu Dia", async ({ page }) => {
    await entrar(page, `${PREFIXO}vendedor.clt@eva-homolog.test`);
    for (const proibido of ["/crm/aquisicao", "/campaigns", "/dashboard"]) {
      await page.goto(`${CRM}${proibido}`);
      await expect.poll(() => caminho(page), { timeout: 30_000 }).toBe("/crm/meu-dia");
    }
  });

  test("[EQP-63] franqueado entra e não alcança a administração", async ({ page }) => {
    await entrar(page, `${PREFIXO}franquia@eva-homolog.test`);
    await page.goto(`${CRM}/admin/users`);
    await expect.poll(() => caminho(page), { timeout: 30_000 }).not.toBe("/admin/users");
  });

  test("[EQP-64] senha errada: mensagem genérica (conta de teste, sem bloqueio do dono)", async ({
    page,
  }) => {
    await origemOficialNasEdges(page);
    await page.goto(`${CRM}/login`);
    await page.getByLabel("E-mail, CPF ou CNPJ").fill("conta-que-nao-existe@eva-homolog.test");
    await page.getByLabel("Senha").fill("senha-errada-de-teste-1");
    await page.getByRole("button", { name: "Entrar" }).click();
    await expect(page.getByText("Credenciais invalidas.")).toBeVisible({ timeout: 30_000 });
  });
});

test.describe("[PAC-9x] Portal do paciente em homologação (só recusas da tela)", () => {
  test.skip(!PACIENTE, "Falta EVA_MATRIZ_PACIENTE_URL (paciente-homolog ainda sem endereço).");
  test("[PAC-90] a página de entrada do paciente abre limpa", async ({ page }) => {
    const erros = vigiar(page);
    await page.goto(`${PACIENTE}/login`);
    await expect(
      page.getByRole("heading", { name: "Bem-vindo ao Portal do paciente" }),
    ).toBeVisible();
    await expect(page.getByRole("button", { name: "Já sou cliente" })).toBeVisible();
    await expect(page.getByRole("button", { name: "Quero ser cliente" })).toBeVisible();
    expect(erros).toEqual([]);
  });

  test("[PAC-91] CPF inválido e celular fixo são recusados na tela, sem pedir código", async ({
    page,
  }) => {
    const pedidos: string[] = [];
    page.on("request", (r) => {
      if (r.method() === "POST" && /\/api\/patient-auth\//.test(r.url())) pedidos.push(r.url());
    });
    await page.goto(`${PACIENTE}/login`);
    await page.getByRole("button", { name: "Quero ser cliente" }).click();
    // One question per step: each refusal stays on its own step.
    await page.getByRole("button", { name: "Continuar" }).click();
    await page.getByLabel("Nome completo", { exact: true }).fill("Paciente de Teste");
    await page.getByRole("button", { name: "Continuar" }).click();
    await page.getByLabel("CPF", { exact: true }).fill("11111111111");
    await page.getByRole("button", { name: "Continuar" }).click();
    await expect(page.getByRole("alert")).toContainText("CPF inválido");
    await page.getByLabel("CPF", { exact: true }).fill("52998224725");
    await page.getByRole("button", { name: "Continuar" }).click();
    await page.getByLabel("Celular com DDD", { exact: true }).fill("4133334444");
    await page.getByRole("button", { name: "Continuar" }).click();
    await expect(page.getByRole("alert")).toContainText("telefone fixo");
    expect(pedidos).toEqual([]);
  });
});
