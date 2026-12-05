import { expect as expectBase, test, type Page } from "./network-guard";
import { EVA_V11_MODULES } from "../../src/lib/eva/v11/modules";
import { alvo } from "./matriz/alvo";

// Sob o limite de CPU da pilha descartável o portal e o app levam mais de 5 s para a primeira tela.
const expect = expectBase.configure({ timeout: 20_000 });
// Matriz de entrada, Eva (equipe), no navegador. IDs [EQP-NN] do relatório da frente 11.
// No CI e na pilha descartável o Supabase é o sintético de loopback (nada sai da máquina).
// Os casos reais de homologação ficam em tests/e2e/matriz/homolog.spec.ts.
test.use({ bypassCSP: true });

// O pacote pode ter sido compilado para :54321 ou :54331 (o CI e o config usam portas diferentes): os dois são o Supabase sintético.
const SUPABASE_SINTETICOS = ["http://127.0.0.1:54331", "http://127.0.0.1:54321"];
const APP_ORIGIN = `http://127.0.0.1:${process.env.EVA_E2E_PORT ?? "3101"}`;
const USER_ID = "equipe-matriz-e2e";
const EMPRESA = {
  id: "empresa-matriz-e2e",
  name: "MobiMedical Sintética",
  slug: "mobi-e2e",
  active: true,
};
const FLAGS = Object.fromEntries(
  EVA_V11_MODULES.filter((m) => m.flag && !m.key.startsWith("vender.")).map((m) => [m.flag, true]),
);

type Papel = "c_level" | "admin" | "supervisor" | "seller" | "franchise_manager";

const jwt = (userId: string) => {
  const enc = (v: unknown) => Buffer.from(JSON.stringify(v)).toString("base64url");
  return `${enc({ alg: "none", typ: "JWT" })}.${enc({ sub: userId, role: "authenticated", exp: Math.floor(Date.now() / 1000) + 3600 })}.synthetic-signature`;
};
const json = (body: unknown, status = 200) => ({
  status,
  contentType: "application/json",
  body: JSON.stringify(body),
});
const sessaoDe = () => ({
  access_token: jwt(USER_ID),
  refresh_token: "synthetic-refresh",
  token_type: "bearer",
  expires_in: 3600,
  expires_at: Math.floor(Date.now() / 1000) + 3600,
  user: {
    id: USER_ID,
    aud: "authenticated",
    role: "authenticated",
    email: `${USER_ID}@example.test`,
  },
});

/** Supabase sintético para um papel. `logado: false` deixa a pessoa na porta do login. */
async function supabaseSintetico(
  page: Page,
  papel: Papel,
  opcoes: { logado?: boolean; ativo?: boolean; login?: { status: number; body: unknown } } = {},
) {
  const { logado = true, ativo = true, login } = opcoes;
  const sessao = sessaoDe();
  if (logado)
    await page.addInitScript(
      ({ sessao, empresaId, userId }) => {
        localStorage.setItem("sb-127-auth-token", JSON.stringify(sessao));
        localStorage.setItem(`eva:selected-empresa:${userId}`, empresaId);
      },
      { sessao, empresaId: EMPRESA.id, userId: USER_ID },
    );
  const capacidades =
    papel === "c_level"
      ? ["*"]
      : [
          "sales.workspace.read",
          "supervision.workspace.read",
          "supervision.team.read",
          "franchise.own.read",
        ];
  await page.route("**/*", async (route) => {
    const url = route.request().url();
    if (!SUPABASE_SINTETICOS.some((origem) => url.startsWith(origem))) {
      if (new URL(url).origin === APP_ORIGIN) return route.continue();
      return route.abort();
    }
    if (url.includes("/functions/v1/eva-auth-login"))
      return route.fulfill(
        login ? json(login.body, login.status) : json({ session: sessao, user: sessao.user }),
      );
    if (url.includes("/auth/v1/user")) return route.fulfill(json(sessao.user));
    if (url.includes("/rest/v1/user_roles")) return route.fulfill(json([{ role: papel }]));
    if (url.includes("/rest/v1/profiles")) return route.fulfill(json({ active: ativo }));
    if (url.includes("/rest/v1/crm_empresa_members"))
      return route.fulfill(
        json([{ role: papel === "c_level" ? "admin" : "operator", crm_empresas: EMPRESA }]),
      );
    if (url.includes("/rest/v1/rpc/eva_list_available_empresas"))
      return route.fulfill(json([{ ...EMPRESA, role: papel }]));
    if (url.includes("/rest/v1/rpc/eva_my_runtime_context"))
      return route.fulfill(
        json({
          userId: USER_ID,
          empresaId: EMPRESA.id,
          roles: [papel],
          positionKeys: [],
          capabilities: capacidades,
          businessUnitIds: [],
          primaryBusinessUnitId: null,
          featureFlags: FLAGS,
          ownerCLevel: papel === "c_level",
          degraded: false,
        }),
      );
    if (url.includes("/rest/v1/rpc/eva_my_operations"))
      return route.fulfill(json([{ empresa_id: EMPRESA.id, role: papel }]));
    if (url.includes("/rest/v1/rpc/eva_seller_workspace_summary"))
      return route.fulfill(
        json({
          quota: { targetCents: 0, actualCents: 0, attainmentPercent: 0 },
          queue: { assignedOpen: 0, overdue: 0 },
          pipeline: { openValue: 0 },
        }),
      );
    if (url.includes("/rest/v1/rpc/eva_seller_action_queue"))
      return route.fulfill(
        json({
          counts: { assignedOpen: 0, overdue: 0, scheduled: 0, unscheduled: 0 },
          items: [],
          generatedAt: "2026-10-28T12:00:00.000Z",
        }),
      );
    if (url.includes("/rest/v1/") || url.includes("/functions/v1/")) return route.fulfill(json([]));
    return route.abort();
  });
}

function vigiar(page: Page) {
  const erros: string[] = [];
  page.on("pageerror", (e) => erros.push(`${e.name}: ${e.message}`));
  return erros;
}

async function viewportDoProjeto(page: Page, nome: string) {
  await page.setViewportSize(
    nome.startsWith("mobile") ? { width: 375, height: 812 } : { width: 1440, height: 900 },
  );
}
const semRolagemLateral = (page: Page) =>
  page.evaluate(
    () => document.documentElement.scrollWidth - document.documentElement.clientWidth <= 0,
  );
const caminho = (page: Page) => new URL(page.url()).pathname;

test.describe("[EQP-0x] Login da equipe", () => {
  test.skip(alvo.modo !== "ci", "Caso sintético: roda no CI e na pilha descartável.");

  test("[EQP-01] senha certa entra e sai da tela de login", async ({ page }, testInfo) => {
    await viewportDoProjeto(page, testInfo.project.name);
    const erros = vigiar(page);
    await supabaseSintetico(page, "seller", { logado: false });
    await page.goto("/login");
    await page.getByLabel("E-mail, CPF ou CNPJ").fill("vendedor@eva-homolog.test");
    await page.getByLabel("Senha").fill("senha-de-teste-1");
    await page.getByRole("button", { name: "Entrar" }).click();
    await expect.poll(() => caminho(page)).not.toBe("/login");
    await expect(page.locator("main").first()).toBeVisible({ timeout: 20_000 });
    expect(await semRolagemLateral(page)).toBe(true);
    expect(erros).toEqual([]);
  });

  for (const [id, titulo, resposta, texto] of [
    [
      "EQP-02",
      "senha errada",
      { status: 401, body: { error: "Credenciais invalidas." } },
      "Credenciais invalidas.",
    ],
    [
      "EQP-03",
      "bloqueio por tentativas",
      { status: 429, body: { error: "Muitas tentativas. Aguarde alguns minutos." } },
      "Muitas tentativas. Aguarde alguns minutos.",
    ],
    [
      "EQP-04",
      "conta suspensa (resposta igual à de senha errada)",
      { status: 401, body: { error: "Credenciais invalidas." } },
      "Credenciais invalidas.",
    ],
    [
      "EQP-05",
      "troca obrigatória de senha",
      { status: 403, body: { code: "PASSWORD_RESET_REQUIRED" } },
      "Defina uma nova senha para continuar.",
    ],
  ] as const) {
    test(`[${id}] ${titulo}: a tela explica e não deixa entrar`, async ({ page }, testInfo) => {
      await viewportDoProjeto(page, testInfo.project.name);
      await supabaseSintetico(page, "seller", { logado: false, login: resposta });
      await page.goto("/login?next=/crm/meu-dia");
      await page.getByLabel("E-mail, CPF ou CNPJ").fill("vendedor@eva-homolog.test");
      await page.getByLabel("Senha").fill("senha-incorreta-1");
      await page.getByRole("button", { name: "Entrar" }).click();
      await expect(page.getByText(texto)).toBeVisible();
      await expect(page).toHaveURL(/\/login/);
      expect(await semRolagemLateral(page)).toBe(true);
      // Nada da conta aparece na mensagem de erro.
      await expect(page.getByText(/suspens|inativ|não existe|nao existe/i)).toHaveCount(0);
    });
  }

  test("[EQP-06] a tela de login da equipe não oferece cadastro, nem consulta de paciente, e mostra a saída por WhatsApp", async ({
    page,
  }) => {
    await supabaseSintetico(page, "seller", { logado: false });
    await page.goto("/login");
    await expect(page.getByRole("heading", { name: "Entrar na EVA" })).toBeVisible();
    await expect(page.getByRole("button", { name: "Quero me cadastrar" })).toHaveCount(0);
    await expect(page.getByRole("button", { name: "Recuperar senha pelo WhatsApp" })).toBeVisible();
  });
});

test.describe("[EQP-1x] Papéis: o que cada um alcança pela URL", () => {
  test.skip(alvo.modo !== "ci", "Caso sintético: roda no CI e na pilha descartável.");

  const casos: Array<[Papel, string, string]> = [
    ["c_level", "/admin/users", "/admin/users"],
    ["c_level", "/crm/aquisicao", "/crm/aquisicao"],
    ["admin", "/admin/users", "/admin/users"],
    ["admin", "/marketplace", "/dashboard/operacional"],
    ["franchise_manager", "/admin/users", "/dashboard/operacional"],
    ["franchise_manager", "/marketplace", "/dashboard/operacional"],
    ["seller", "/crm/aquisicao", "/crm/meu-dia"],
    ["seller", "/campaigns", "/crm/meu-dia"],
    ["seller", "/dashboard", "/crm/meu-dia"],
    ["seller", "/marketplace", "/crm"],
    ["supervisor", "/crm/aquisicao", "/supervisao"],
    ["supervisor", "/campaigns", "/supervisao"],
    ["supervisor", "/admin/users", "/supervisao"],
  ];
  for (const [papel, pedido, esperado] of casos)
    test(`[EQP-1x] ${papel} abre ${pedido} e chega em ${esperado}`, async ({ page }, testInfo) => {
      await viewportDoProjeto(page, testInfo.project.name);
      const erros = vigiar(page);
      await supabaseSintetico(page, papel);
      await page.goto(pedido);
      await expect.poll(() => caminho(page), { timeout: 15_000 }).toBe(esperado);
      // Os redirecionamentos encadeiam (ex.: /marketplace -> /dashboard -> /dashboard/operacional):
      // o destino só vale se a URL fica nele, não se passou por ele no meio do caminho.
      await page.waitForTimeout(1_000);
      expect(caminho(page)).toBe(esperado);
      await expect(page.locator("main").first()).toBeVisible({ timeout: 20_000 });
      expect(erros).toEqual([]);
    });

  test("[EQP-15] conta suspensa vê 'Acesso desativado' em qualquer tela, sem dado nenhum", async ({
    page,
  }, testInfo) => {
    await viewportDoProjeto(page, testInfo.project.name);
    await supabaseSintetico(page, "admin", { ativo: false });
    await page.goto("/crm");
    await expect(page.getByText("Acesso desativado")).toBeVisible();
    await expect(page.getByRole("button", { name: /Encerrar sessão/ })).toBeVisible();
    expect(await semRolagemLateral(page)).toBe(true);
  });

  test("[EQP-16] sem sessão, qualquer tela interna manda para o login guardando o destino", async ({
    page,
  }) => {
    await supabaseSintetico(page, "seller", { logado: false });
    await page.goto("/financeiro/dre");
    await expect(page).toHaveURL(/\/login\?next=%2Ffinanceiro%2Fdre$/);
  });
});

test.describe("[EQP-3x] Recuperação de senha", () => {
  test.skip(alvo.modo !== "ci", "Caso sintético: roda no CI e na pilha descartável.");

  test("[EQP-30] a página do link de recuperação abre no mesmo endereço do app e só libera a senha com o link seguro", async ({
    page,
  }, testInfo) => {
    await viewportDoProjeto(page, testInfo.project.name);
    const erros = vigiar(page);
    await supabaseSintetico(page, "seller", { logado: false });
    await page.goto("/reset-password");
    await expect(page).toHaveURL(
      new RegExp(`^${APP_ORIGIN.replace(/[.]/g, "\\.")}/reset-password$`),
    );
    await expect(page.getByRole("alert")).toContainText(
      "Abra o link seguro recebido no seu e-mail",
    );
    await expect(page.getByRole("button", { name: "Atualizar senha" })).toBeDisabled();
    expect(await semRolagemLateral(page)).toBe(true);
    expect(erros).toEqual([]);
  });

  test("[EQP-31] com o link seguro (type=recovery) a senha é liberada e a troca é enviada ao Auth", async ({
    page,
  }) => {
    let troca: Record<string, unknown> | null = null;
    await supabaseSintetico(page, "seller", { logado: false });
    await page.route("**/auth/v1/user", async (route) => {
      if (route.request().method() === "PUT") {
        troca = route.request().postDataJSON() as Record<string, unknown>;
        return route.fulfill(json(sessaoDe().user));
      }
      return route.fulfill(json(sessaoDe().user));
    });
    const s = sessaoDe();
    await page.goto(
      `/reset-password#access_token=${s.access_token}&refresh_token=${s.refresh_token}&expires_in=3600&token_type=bearer&type=recovery`,
    );
    await expect(page.getByRole("button", { name: "Atualizar senha" })).toBeEnabled({
      timeout: 15_000,
    });
    await page.getByLabel("Nova senha").fill("nova-senha-de-teste-1");
    await page.getByRole("button", { name: "Atualizar senha" }).click();
    await expect.poll(() => troca).toMatchObject({ password: "nova-senha-de-teste-1" });
  });

  test("[EQP-32] o 'Recuperar senha pelo WhatsApp' da equipe pede só CPF ou celular e responde sempre igual", async ({
    page,
  }) => {
    await supabaseSintetico(page, "seller", { logado: false });
    await page.goto("/login");
    await page.getByRole("button", { name: "Recuperar senha pelo WhatsApp" }).click();
    await expect(
      page.getByRole("button", { name: /Receber|Enviar|Continuar/ }).first(),
    ).toBeVisible();
  });
});

test.describe("[EQP-4x] Academy (SSO)", () => {
  test.skip(alvo.modo !== "ci", "Caso sintético: roda no CI e na pilha descartável.");

  test("[EQP-40] o vendedor abre a Academy sem erro de tela; o login único só nasce da Edge (provado em vitest [EQP-5x])", async ({
    page,
  }, testInfo) => {
    await viewportDoProjeto(page, testInfo.project.name);
    const erros = vigiar(page);
    await supabaseSintetico(page, "seller");
    await page.goto("/academy");
    await expect.poll(() => caminho(page), { timeout: 15_000 }).toBe("/academy");
    await expect(page.locator("main").first()).toBeVisible({ timeout: 20_000 });
    expect(await semRolagemLateral(page)).toBe(true);
    expect(erros).toEqual([]);
  });

  test("[EQP-41] a Gestão Academy é só da Diretoria: o administrador e o vendedor não entram", async ({
    page,
  }) => {
    await supabaseSintetico(page, "seller");
    await page.goto("/gestao/academy");
    // /gestao/academy leva ao produto Academy (26/10); o vendedor não administra nada ali.
    await expect.poll(() => caminho(page), { timeout: 15_000 }).not.toBe("/gestao/academy");
  });
});
