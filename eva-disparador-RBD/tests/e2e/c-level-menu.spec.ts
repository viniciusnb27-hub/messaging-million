import { expect, test, type Page } from "./network-guard";
import { C_LEVEL_SPACES } from "../../src/lib/eva/c-level-spaces";
import { EVA_V11_MODULES } from "../../src/lib/eva/v11/modules";

// Opens every destination of the executive (Diretoria) menu as a synthetic
// c_level owner and records, per screen: render crash (page error boundary,
// the root 500 screen, uncaught errors such as RangeError), 4xx/5xx responses
// and console errors. The Supabase API is the synthetic loopback one (empty
// lists by default), so this certifies that the screens survive empty data,
// not production data or real authentication.
test.use({ bypassCSP: true });

const SUPABASE = "http://127.0.0.1:54331";
const APP_ORIGIN = `http://127.0.0.1:${process.env.EVA_E2E_PORT ?? "3101"}`;
const USER_ID = "diretoria-e2e";
const empresa = {
  id: "empresa-mobi-e2e",
  name: "MobiMedical Sintética",
  slug: "mobi-e2e",
  active: true,
};

// Every module flag on, as for an enabled MobiMedical. With a flag off the
// route guard sends the owner to another screen, which this survey reports.
const featureFlags = {
  ...Object.fromEntries(
    EVA_V11_MODULES.filter((module) => module.flag && !module.key.startsWith("vender.")).map(
      (module) => [module.flag, true],
    ),
  ),
  // A Bússola tem rota própria em /sistema, fora do inventário de módulos.
  "eva.bussola_gestao": true,
  // As abas da Clínica ficam atrás desta flag, também fora do inventário de módulos.
  "eva.clinic_backoffice": true,
};

const destinations = [
  ...new Map(
    C_LEVEL_SPACES.flatMap((space) => [
      { label: space.title, href: space.href },
      ...space.items.map((item) => ({ label: item.label, href: item.href })),
    ]).map((item) => [item.href, item]),
  ).values(),
];

// The health screen shows the app's own readiness probe; in this isolated run
// there are no backends behind it, so 503 is the correct answer there.
const EXPECTED_HTTP: Readonly<Record<string, readonly string[]>> = {
  // Sem rede no E2E: a sonda do portal (pelo servidor do CRM) responde 502, como o /readyz responde 503.
  "/sistema/saude": ["503 /readyz", "502 /api/system-health/portal-release"],
};

function jwt(userId: string) {
  const enc = (value: unknown) => Buffer.from(JSON.stringify(value)).toString("base64url");
  return `${enc({ alg: "none", typ: "JWT" })}.${enc({ sub: userId, role: "authenticated", exp: Math.floor(Date.now() / 1000) + 3600 })}.synthetic-signature`;
}

async function asDiretoria(page: Page) {
  const json = (body: unknown) => ({
    status: 200,
    contentType: "application/json",
    body: JSON.stringify(body),
  });
  const user = {
    id: USER_ID,
    aud: "authenticated",
    role: "authenticated",
    email: `${USER_ID}@example.test`,
  };
  const session = {
    access_token: jwt(USER_ID),
    refresh_token: "synthetic-refresh",
    token_type: "bearer",
    expires_in: 3600,
    expires_at: Math.floor(Date.now() / 1000) + 3600,
    user,
  };
  await page.addInitScript(
    ({ session, empresaId, userId }) => {
      localStorage.setItem("sb-127-auth-token", JSON.stringify(session));
      localStorage.setItem(`eva:selected-empresa:${userId}`, empresaId);
    },
    { session, empresaId: empresa.id, userId: USER_ID },
  );
  await page.route("**/*", async (route) => {
    const url = route.request().url();
    if (!url.startsWith(SUPABASE)) {
      if (new URL(url).origin === APP_ORIGIN) return route.continue();
      return route.abort();
    }
    if (url.includes("/auth/v1/user")) return route.fulfill(json(user));
    if (url.includes("/rest/v1/user_roles")) return route.fulfill(json([{ role: "c_level" }]));
    if (url.includes("/rest/v1/profiles")) return route.fulfill(json({ active: true }));
    if (url.includes("/rest/v1/crm_empresa_members"))
      return route.fulfill(json([{ role: "c_level", crm_empresas: empresa }]));
    if (url.includes("/rest/v1/rpc/eva_list_available_empresas"))
      return route.fulfill(json([{ ...empresa, role: "c_level" }]));
    if (url.includes("/rest/v1/rpc/eva_my_runtime_context"))
      return route.fulfill(
        json({
          userId: USER_ID,
          empresaId: empresa.id,
          roles: ["c_level"],
          positionKeys: [],
          capabilities: ["*"],
          businessUnitIds: [],
          primaryBusinessUnitId: null,
          featureFlags,
          ownerCLevel: true,
          degraded: false,
        }),
      );
    if (url.includes("/rest/v1/rpc/eva_my_operations"))
      return route.fulfill(json([{ empresa_id: empresa.id, role: "c_level" }]));
    if (url.includes("/rest/v1/") || url.includes("/functions/v1/")) return route.fulfill(json([]));
    return route.abort();
  });
}

type ScreenReport = {
  href: string;
  label: string;
  finalPath: string;
  screenError: string[];
  httpErrors: string[];
  consoleErrors: string[];
};

for (const destination of destinations) {
  test(`Diretoria opens ${destination.href} (${destination.label})`, async ({ page }, testInfo) => {
    test.skip(testInfo.project.name !== "desktop-chromium", "Menu survey runs once, on desktop.");
    const report: ScreenReport = {
      href: destination.href,
      label: destination.label,
      finalPath: "",
      screenError: [],
      httpErrors: [],
      consoleErrors: [],
    };
    page.on("pageerror", (error) => report.screenError.push(`${error.name}: ${error.message}`));
    page.on("console", (message) => {
      if (message.type() !== "error") return;
      const text = message.text();
      if (text.includes("[page] render failed")) report.screenError.push(text.slice(0, 300));
      report.consoleErrors.push(text.slice(0, 300));
    });
    page.on("response", (response) => {
      if (response.status() >= 400)
        report.httpErrors.push(`${response.status()} ${new URL(response.url()).pathname}`);
    });

    await asDiretoria(page);
    await page.goto(destination.href);
    await expect(page.locator("main").first()).toBeVisible();
    // Screens that poll (Saúde dos sistemas) never reach network idle.
    await page.waitForLoadState("networkidle", { timeout: 10_000 }).catch(() => undefined);

    report.finalPath = new URL(page.url()).pathname;
    if (await page.getByText("Esta página não carregou").count())
      report.screenError.push("root 500 screen");
    await testInfo.attach("c-level-screen.json", {
      body: JSON.stringify(report, null, 2),
      contentType: "application/json",
    });
    console.log(`C_LEVEL_MENU ${JSON.stringify(report)}`);

    // A menu item must open its own screen, not bounce to another one.
    expect(report.finalPath).toBe(destination.href);
    expect(report.screenError).toEqual([]);
    const expectedHttp = EXPECTED_HTTP[destination.href] ?? [];
    const unexpectedHttp = report.httpErrors.filter((entry) => !expectedHttp.includes(entry));
    expect(unexpectedHttp).toEqual([]);
    // The browser logs each expected failed response as an anonymous
    // "Failed to load resource" line; drop exactly that many.
    let tolerated = report.httpErrors.length - unexpectedHttp.length;
    const unexpectedConsole = report.consoleErrors.filter(
      (text) => !(text.startsWith("Failed to load resource") && tolerated-- > 0),
    );
    expect(unexpectedConsole).toEqual([]);
  });
}

// Aquisição é o painel de anúncios da Diretoria: sem rolagem lateral em 375px nem em 1440px,
// sem cartões de conexão nem lista de contatos, e com estado vazio que leva a Integrações.
const ROAS_COM_DADOS = {
  period: { start: "2026-09-27", end: "2026-10-26" },
  rows: [
    {
      channel: "ANUNCIO_META",
      campaign_key: "mei_curitiba_out",
      campaign_name: "MEI Curitiba",
      cost_center: "",
      spend_cents: 150000,
      leads: 30,
      conversations: 20,
      trials: null,
      signups: 5,
      sales: 6,
      revenue_cents: 360000,
      ai_cost_cents: 0,
    },
    {
      channel: "SITE",
      campaign_key: "",
      campaign_name: null,
      cost_center: "",
      spend_cents: 0,
      leads: 10,
      conversations: 4,
      trials: null,
      signups: 1,
      sales: 1,
      revenue_cents: 60000,
      ai_cost_cents: 0,
    },
  ],
};

for (const viewport of [
  { width: 375, height: 812 },
  { width: 1440, height: 900 },
]) {
  test(`Aquisição vazia cabe em ${viewport.width}px e leva a Integrações`, async ({
    page,
  }, testInfo) => {
    test.skip(testInfo.project.name !== "desktop-chromium", "Menu survey runs once, on desktop.");
    await page.setViewportSize(viewport);
    await asDiretoria(page);
    await page.goto("/crm/aquisicao");
    await expect(page.getByTestId("acquisition-page")).toBeVisible();
    await expect(page.getByText("Nenhuma conta de anúncio conectada")).toBeVisible();
    await expect(page.getByRole("link", { name: "Conectar em Integrações" })).toHaveAttribute(
      "href",
      "/integracoes",
    );
    await expect(page.getByTestId("acq-connection-meta_capi")).toHaveCount(0);
    await expect(page.getByText("Contatos recentes")).toHaveCount(0);
    const overflow = await page.evaluate(
      () => document.documentElement.scrollWidth - document.documentElement.clientWidth,
    );
    expect(overflow).toBeLessThanOrEqual(0);
  });

  test(`Aquisição com dados cabe em ${viewport.width}px sem rolagem lateral`, async ({
    page,
  }, testInfo) => {
    test.skip(testInfo.project.name !== "desktop-chromium", "Menu survey runs once, on desktop.");
    await page.setViewportSize(viewport);
    await asDiretoria(page);
    await page.route("**/rest/v1/rpc/eva_roas_report", (route) =>
      route.fulfill({
        status: 200,
        contentType: "application/json",
        body: JSON.stringify(ROAS_COM_DADOS),
      }),
    );
    await page.goto("/crm/aquisicao");
    await expect(page.getByTestId("ads-kpi-roas")).toBeVisible();
    await expect(page.getByTestId("ads-kpi-spend")).toBeVisible();
    await expect(page.getByTestId("ads-funnel")).toBeVisible();
    await expect(page.getByTestId("ads-chart-channel")).toBeVisible();
    await expect(page.getByTestId("ads-table-channel")).toBeVisible();
    await page.getByRole("tab", { name: "Por campanha" }).click();
    await expect(page.getByTestId("ads-table-campaign")).toContainText("MEI Curitiba");
    await page.getByRole("tab", { name: "Links de rastreio" }).click();
    await expect(page.getByTestId("acq-links-tool")).toBeVisible();
    const overflow = await page.evaluate(
      () => document.documentElement.scrollWidth - document.documentElement.clientWidth,
    );
    expect(overflow).toBeLessThanOrEqual(0);
  });
}

// Decisão do dono de 26/10 (item 8): a Diretoria administra e não vende. O menu não leva a
// tela pessoal de vendedor e a URL direta vai para a visão gerencial, em 375px e em 1440px.
const TELAS_PESSOAIS: ReadonlyArray<readonly [string, string]> = [
  ["/crm/meu-dia", "/dashboard"],
  ["/crm/vendas", "/empresa"],
  ["/franquia/vender", "/gestao/franquias"],
];

test("o menu da Diretoria não tem tela pessoal de vendedor", async () => {
  const hrefs = destinations.map((destination) => destination.href);
  for (const [pessoal] of TELAS_PESSOAIS) expect(hrefs).not.toContain(pessoal);
  for (const gerencial of ["/crm", "/crm/clientes", "/crm/aquisicao", "/gestao/equipe"])
    expect(hrefs).toContain(gerencial);
});

for (const viewport of [
  { width: 375, height: 812 },
  { width: 1440, height: 900 },
]) {
  for (const [pessoal, gerencial] of TELAS_PESSOAIS) {
    test(`Diretoria em ${pessoal} vai para ${gerencial} (${viewport.width}px)`, async ({
      page,
    }, testInfo) => {
      test.skip(testInfo.project.name !== "desktop-chromium", "Menu survey runs once, on desktop.");
      await page.setViewportSize(viewport);
      await asDiretoria(page);
      await page.goto(pessoal);
      await expect.poll(() => new URL(page.url()).pathname, { timeout: 15_000 }).toBe(gerencial);
      await expect(page.locator("main").first()).toBeVisible();
      await expect(page.getByText("Esta página não carregou")).toHaveCount(0);
      if (viewport.width === 375) {
        await expect(page.getByRole("link", { name: "Meu Dia" })).toHaveCount(0);
        await expect(page.getByRole("link", { name: "Minhas vendas" })).toHaveCount(0);
      }
    });
  }
}

// Decisões do dono de 26/10 (itens 10 a 13): telas escondidas saem do menu e a URL antiga
// abre o destino novo; o Éden vira o capítulo "Como a Eva é construída e publicada" do Manual.
const TELAS_ESCONDIDAS: ReadonlyArray<readonly [string, string]> = [
  ["/agentes/workflows", "/fluxos"],
  // Pedidos 1, 8 a 13, 27 e 28 (navegação da Diretoria simplificada).
  ["/agentes/orquestra", "/fluxos"],
  ["/ajuste-ia", "/sistema"],
  ["/connect", "/integracoes"],
  ["/crm/mobimedical-archive", "/crm"],
  ["/crm/mobimedical-auth-reconcile", "/crm"],
  ["/cockpit", "/dashboard"],
  ["/warmup", "/devices"],
  ["/devices/plano", "/devices"],
  // Item 14 (limpeza do menu da Diretoria, aprovada pelo dono).
  ["/reports/ai", "/dashboard"],
  ["/financeiro/orcamento", "/financeiro"],
  ["/financeiro/planejamento", "/financeiro"],
  ["/financeiro/dividas", "/financeiro"],
  ["/emails", "/campaigns"],
  ["/prospecting", "/crm"],
  ["/appointments", "/crm"],
  ["/integracoes/dados-publicos", "/integracoes"],
  ["/agentes/factory", "/fluxos"],
  // Trem 3: fusões de tela (a rota antiga redireciona, sem 404).
  ["/agents", "/fluxos"],
  ["/logs", "/inbox"],
  ["/transfers", "/inbox"],
  ["/gestao/revendas", "/gestao/equipe"],
  ["/gestao/bi", "/financeiro/dre"],
  ["/financeiro/gestao", "/financeiro"],
  ["/sistema/live-map", "/sistema"],
  ["/integracoes/mcp", "/integracoes"],
  ["/governanca/rollout", "/empresa"],
  ["/governanca/seguranca", "/empresa"],
  ["/eden", "/sistema/manual/como-a-eva-e-construida"],
  ["/eden/consultar", "/sistema/manual/como-a-eva-e-construida"],
];

test("o menu da Diretoria não tem as telas escondidas nem o Éden", async () => {
  const hrefs = destinations.map((destination) => destination.href);
  for (const [antiga] of TELAS_ESCONDIDAS) expect(hrefs).not.toContain(antiga);
  expect(hrefs).toContain("/sistema/manual");
  // Aquisição fica; Metas voltou ao menu (Trem 1).
  for (const mantida of ["/crm/aquisicao", "/fluxos", "/inbox"]) expect(hrefs).toContain(mantida);
});

for (const viewport of [
  { width: 375, height: 812 },
  { width: 1440, height: 900 },
]) {
  for (const [antiga, destino] of TELAS_ESCONDIDAS) {
    test(`Diretoria em ${antiga} vai para ${destino} (${viewport.width}px)`, async ({
      page,
    }, testInfo) => {
      test.skip(testInfo.project.name !== "desktop-chromium", "Menu survey runs once, on desktop.");
      await page.setViewportSize(viewport);
      await asDiretoria(page);
      await page.goto(antiga);
      await expect.poll(() => new URL(page.url()).pathname, { timeout: 15_000 }).toBe(destino);
      await expect(page.locator("main").first()).toBeVisible();
      await expect(page.getByText("Esta página não carregou")).toHaveCount(0);
    });
  }
}

// Item 14 (juntar, só no menu): as telas juntadas aparecem como atalhos na tela-mãe.
const JUNTADAS: ReadonlyArray<readonly [string, readonly string[]]> = [
  ["/dashboard", ["/reports", "/operacao"]],
];

for (const viewport of [
  { width: 375, height: 812 },
  { width: 1440, height: 900 },
]) {
  for (const [mae, filhos] of JUNTADAS) {
    test(`${mae} mostra as telas juntadas (${viewport.width}px)`, async ({ page }, testInfo) => {
      test.skip(testInfo.project.name !== "desktop-chromium", "Menu survey runs once, on desktop.");
      await page.setViewportSize(viewport);
      await asDiretoria(page);
      await page.goto(mae);
      const atalhos = page.getByRole("navigation", { name: "Também nesta área" });
      await expect(atalhos).toBeVisible({ timeout: 15_000 });
      for (const filho of filhos)
        await expect(atalhos.locator(`a[href="${filho}"]`)).toHaveCount(1);
    });
  }
}

// Item 14 (Éden como Manual): as decisões úteis do antigo Éden viram capítulo de leitura.
test("o capítulo Como a Eva decide abre no Manual, sem botão de registrar", async ({
  page,
}, testInfo) => {
  test.skip(testInfo.project.name !== "desktop-chromium", "Menu survey runs once, on desktop.");
  await asDiretoria(page);
  await page.goto("/sistema/manual/como-a-eva-decide");
  await expect(page.getByRole("heading", { name: "Como a Eva decide", level: 2 })).toBeVisible({
    timeout: 15_000,
  });
  await expect(page.getByRole("button", { name: /Registrar/ })).toHaveCount(0);
});
