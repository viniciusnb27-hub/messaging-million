import { expect, test, type Page } from "./network-guard";
import { SUPABASE, asDiretoria } from "./diretoria-fixture";

// Painel "Hoje" do disparo, dentro de /campaigns, em 375px e 1440px com dados sintéticos.
test.use({ bypassCSP: true });

const VIEWPORTS = [
  { name: "celular", width: 375, height: 812 },
  { name: "desktop", width: 1440, height: 900 },
];

const json = (body: unknown, status = 200) => ({
  status,
  contentType: "application/json",
  body: JSON.stringify(body),
});

const HOJE = {
  generatedAt: "2026-10-28T15:30:00Z",
  day: "2026-10-28",
  sent: 420,
  goal: 1400,
  replies: 31,
  conversations: { active: 12, transferred: 2, evaMessages: 96 },
  proposals: { sent: 5, accepted: 2, confirmed: 1 },
  payments: { count: 1, cents: 14990 },
  aiCost: { cents: 1250, calls: 80, capCents: 10000, status: "ok" },
  chips: { active: 10, paused: 1, blocked: 1, offline: 0, warming: 2, total: 12 },
  optOuts: { count: 18, pct: 4.3, limitPct: 3 },
  blockRate: { pct: 16.7, limitPct: 10 },
  alerts: [
    { code: "sair_alto", level: "alert", value: 4.3, limit: 3 },
    { code: "bloqueio_alto", level: "alert", value: 16.7, limit: 10 },
  ],
};

async function withHoje(page: Page, calls: string[]) {
  await asDiretoria(page);
  await page.route(`${SUPABASE}/rest/v1/**`, async (route) => {
    const url = route.request().url();
    if (url.includes("/rest/v1/rpc/")) {
      const fn = /\/rpc\/([a-z0-9_]+)/.exec(url)?.[1] ?? "";
      calls.push(fn);
      if (fn === "eva_disparo_hoje") return route.fulfill(json(HOJE));
      if (fn === "eva_blast_campaign_metrics") return route.fulfill(json([]));
      return route.fallback();
    }
    if (url.includes("/rest/v1/blast_campaigns")) return route.fulfill(json([]));
    if (url.includes("/rest/v1/email_campaigns")) return route.fulfill(json([]));
    return route.fallback();
  });
}

for (const viewport of VIEWPORTS) {
  test(`Campanhas: painel Hoje em ${viewport.width}px (${viewport.name})`, async ({
    page,
  }, testInfo) => {
    test.skip(testInfo.project.name !== "desktop-chromium", "O tamanho é definido aqui.");
    await page.setViewportSize({ width: viewport.width, height: viewport.height });
    const calls: string[] = [];
    await withHoje(page, calls);
    await page.goto("/campaigns");

    const panel = page.getByTestId("disparo-hoje");
    await expect(panel).toBeVisible({ timeout: 30_000 });
    await expect(page.getByTestId("disparo-hoje-enviados")).toContainText("420");
    await expect(page.getByTestId("disparo-hoje-enviados")).toContainText("1.400");
    await expect(panel.getByText("Vendas pagas")).toBeVisible();
    await expect(panel.getByText("Custo de IA")).toBeVisible();
    await expect(page.getByTestId("disparo-hoje-chips")).toContainText("10 ativos");
    await expect(page.getByTestId("disparo-hoje-alertas").getByRole("alert")).toHaveCount(2);
    await expect(panel.getByText(/pedindo para sair/)).toBeVisible();
    await expect(page.getByText(/sair_alto|bloqueio_alto|eva_disparo/)).toHaveCount(0);
    expect(calls).toContain("eva_disparo_hoje");

    const overflow = await page.evaluate(
      () => document.documentElement.scrollWidth - document.documentElement.clientWidth,
    );
    expect(overflow, "rolagem lateral").toBeLessThanOrEqual(0);
  });
}
