import { expect, test } from "@playwright/test";
import { alvo } from "./alvo";

// Smoke de produção SEM LOGIN, só leitura. IDs [SMK-NN] do relatório da frente 11.
// Regras: não preenche campo, não clica em enviar, não pede código, não erra senha nem PIN, não cria
// conta. Só abre as páginas de entrada, confere que carregam, sem erro de console e sem rolagem
// lateral, em 375px e 1440px. Roda só com EVA_MATRIZ_ALVO=producao (playwright.matriz.config.ts).
test.skip(
  alvo.modo !== "producao",
  "Só roda contra produção, de propósito: EVA_MATRIZ_ALVO=producao.",
);

const ORIGEM = new URL(alvo.baseUrl).origin;
const PROIBIDOS = [
  /\/functions\/v1\/eva-auth-login/,
  /\/functions\/v1\/eva-patient-/,
  /\/api\/patient-auth\/(otp|pin|registration|phone|unlock|first-access\/redeem)/,
  /\/auth\/v1\/(token|otp|signup|recover|verify)/,
];

const PAGINAS: Array<{ id: string; caminho: string; titulo: RegExp }> = [
  { id: "SMK-01", caminho: "/login", titulo: /Entrar na EVA/ },
  {
    id: "SMK-02",
    caminho: "/login?acesso=paciente",
    titulo: /Portal do paciente|Acesse sua saúde|Entre com CPF|Bem-vindo/,
  },
  { id: "SMK-03", caminho: "/reset-password", titulo: /Nova senha|Recupere seu acesso/ },
  { id: "SMK-04", caminho: "/healthz", titulo: /./ },
];

for (const pagina of PAGINAS) {
  test(`[${pagina.id}] ${pagina.caminho} carrega sem erro de console e sem rolagem lateral`, async ({
    page,
  }, testInfo) => {
    await page.setViewportSize(
      testInfo.project.name.includes("375")
        ? { width: 375, height: 812 }
        : { width: 1440, height: 900 },
    );
    const errosDeConsole: string[] = [];
    const errosDePagina: string[] = [];
    const pedidos: string[] = [];
    page.on("console", (m) => {
      if (m.type() === "error") errosDeConsole.push(m.text().slice(0, 300));
    });
    page.on("pageerror", (e) => errosDePagina.push(`${e.name}: ${e.message}`));
    page.on("request", (r) => pedidos.push(`${r.method()} ${r.url()}`));

    const resposta = await page.goto(`${ORIGEM}${pagina.caminho}`, {
      waitUntil: "domcontentloaded",
    });
    expect(resposta?.status(), "status HTTP da página").toBeLessThan(400);
    if (pagina.caminho === "/healthz") {
      await expect(page.locator("body")).not.toBeEmpty();
    } else {
      await expect(page.getByRole("heading").first()).toBeVisible({ timeout: 20_000 });
      await expect(page.locator("body")).toContainText(pagina.titulo);
    }
    await page.waitForLoadState("networkidle", { timeout: 20_000 }).catch(() => undefined);

    expect(errosDePagina).toEqual([]);
    expect(errosDeConsole).toEqual([]);
    const rolagem = await page.evaluate(
      () => document.documentElement.scrollWidth - document.documentElement.clientWidth,
    );
    expect(rolagem).toBeLessThanOrEqual(0);
    // Nada de login, código ou cadastro pode ter sido disparado só por abrir a página.
    expect(
      pedidos.filter((p) => p.startsWith("POST") && PROIBIDOS.some((regra) => regra.test(p))),
    ).toEqual([]);
  });
}
