import { expect, test } from "./network-guard";
import type { Page } from "./network-guard";
import { EMPRESA, SUPABASE, asDiretoria } from "./diretoria-fixture";

// Tela única "Chips" (/devices) em 375px e 1440px, com dados sintéticos: estado de cada chip em
// português, só as ações válidas, selo do aquecimento automático e redirecionamento das telas
// antigas (Aquecimento e Plano de chips). Não certifica dado real.
test.use({ bypassCSP: true });

const now = Date.now();
const iso = (offsetMs = 0) => new Date(now + offsetMs).toISOString();

const DEVICE_BASE = {
  provider: "uazapi",
  qr_code: null,
  pair_code: null,
  provider_state: null,
  last_health_check_at: iso(-60_000),
  last_error_code: null,
  circuit_open_until: null,
  failure_streak: 0,
  last_connected_at: iso(-3_600_000),
  created_at: iso(-86_400_000),
};

const DEVICES = [
  {
    ...DEVICE_BASE,
    id: "d-vende",
    name: "Chip 01",
    instance_name: "chip01",
    status: "connected",
    phone_number: "5541999990001",
  },
  {
    ...DEVICE_BASE,
    id: "d-aquece",
    name: "Chip 02 com um nome bem comprido para testar o corte",
    instance_name: "chip02",
    status: "connected",
    phone_number: "5541999990002",
  },
  {
    ...DEVICE_BASE,
    id: "d-off",
    name: "Chip 03",
    instance_name: "chip03",
    status: "disconnected",
    phone_number: null,
    failure_streak: 3,
  },
  {
    ...DEVICE_BASE,
    id: "d-quarentena",
    name: "Chip 04",
    instance_name: "chip04",
    status: "connected",
    phone_number: "5541999990004",
  },
  {
    ...DEVICE_BASE,
    id: "d-aposentado",
    name: "Chip 05",
    instance_name: "chip05",
    status: "connected",
    phone_number: "5541999990005",
  },
  {
    ...DEVICE_BASE,
    id: "d-novo",
    name: "Chip 06",
    instance_name: "chip06",
    status: "connected",
    phone_number: "5541999990006",
  },
];

const automind = (patch: Record<string, unknown>) => ({
  status: "enrolled",
  lastOperation: "enroll",
  lastTrigger: null,
  errorCode: null,
  enrolledAt: iso(-2 * 86_400_000),
  removedAt: null,
  stale: false,
  daysInWarmup: 2,
  requiredDays: 7,
  released: false,
  score: 55,
  ready: false,
  connected: true,
  healthScore: 1,
  failureStreak: 0,
  ...patch,
});

function warmupOverview(automindEnabled: boolean) {
  return {
    mechanism: "automind",
    enabled: automindEnabled,
    requiredDays: 7,
    budgetConfigured: true,
    ownerCanManage: true,
    automindEnabled,
    automindGate: automindEnabled ? null : "automind_warmup_disabled",
    pool: [
      {
        memberId: "m1",
        deviceId: "d-aquece",
        deviceName: "Chip 02",
        persona: "Ana",
        active: true,
        status: "connected",
        phoneSuffix: "0002",
        provider: "uazapi",
        inSalesRotation: false,
        automind: automind({}),
      },
      {
        memberId: "m2",
        deviceId: "d-aposentado",
        deviceName: "Chip 05",
        persona: "Beto",
        active: false,
        status: "connected",
        phoneSuffix: "0005",
        provider: "uazapi",
        inSalesRotation: false,
        automind: automind({ status: "removed", lastOperation: "remove" }),
      },
    ],
    candidates: [{ deviceId: "d-novo", name: "Chip 06", status: "connected", phoneSuffix: "0006" }],
  };
}

const poolChip = (deviceId: string, stage: string) => ({
  deviceId,
  name: deviceId,
  phoneNumber: null,
  status: "connected",
  capacity: {
    inPool: true,
    stage,
    limit: 200,
    connected: true,
    used: { total: 12, otp: 1, reply: 6, blast: 5 },
    remaining: { otp: 20, reply: 60, blast: 90 },
  },
});

const POOL_OVERVIEW = {
  empresaId: EMPRESA.id,
  enabled: true,
  ownerCanManage: true,
  settings: {
    dailyLimit: 200,
    rampDailyLimit: 50,
    otpPct: 20,
    replyMinPct: 30,
    blastMaxPct: 50,
    otpSpillHour: 20,
    otpEnabled: true,
    replyEnabled: true,
    blastEnabled: true,
  },
  chips: [
    poolChip("d-vende", "ativo"),
    poolChip("d-quarentena", "quarentena"),
    poolChip("d-aposentado", "aposentado"),
  ],
};

async function chipsFixture(page: Page, options: { automindEnabled: boolean }) {
  await asDiretoria(page);
  const json = (body: unknown) => ({
    status: 200,
    contentType: "application/json",
    body: JSON.stringify(body),
  });
  await page.route("**/*", async (route) => {
    const url = route.request().url();
    if (!url.startsWith(SUPABASE)) return route.fallback();
    if (url.includes("/rest/v1/devices")) return route.fulfill(json(DEVICES));
    if (url.includes("/rest/v1/device_empresa_assignments")) {
      return route.fulfill(
        json(DEVICES.map((d) => ({ device_id: d.id, product_key: "MOBIMEDICAL" }))),
      );
    }
    if (url.includes("/functions/v1/automind-warmup")) {
      return route.fulfill(json(warmupOverview(options.automindEnabled)));
    }
    if (url.includes("/rest/v1/rpc/eva_chip_pool_overview")) {
      return route.fulfill(json(POOL_OVERVIEW));
    }
    return route.fallback();
  });
}

const VIEWPORTS = [
  { name: "celular", width: 375, height: 812 },
  { name: "desktop", width: 1440, height: 900 },
];

for (const viewport of VIEWPORTS) {
  test(`Chips em ${viewport.width}px (${viewport.name}): estados, ações e selo`, async ({
    page,
  }, testInfo) => {
    test.skip(testInfo.project.name !== "desktop-chromium", "O tamanho é definido aqui.");
    await page.setViewportSize({ width: viewport.width, height: viewport.height });
    const errors: string[] = [];
    page.on("pageerror", (error) => errors.push(`${error.name}: ${error.message}`));
    await chipsFixture(page, { automindEnabled: false });
    await page.goto("/devices");

    await expect(page.getByRole("heading", { name: "Chips", exact: true }).first()).toBeVisible({
      timeout: 30_000,
    });
    for (const text of [
      "Conectado e vendendo",
      "Aquecendo — dia 3 de 7",
      "Desconectado — reconectar",
      "Em quarentena",
      "Aposentado",
      "Conectado — pronto para aquecer",
      "Reconectar com QR",
      "Hoje: 12 de 200 mensagens",
    ]) {
      await expect(page.getByText(text).first(), text).toBeVisible({ timeout: 15_000 });
    }
    // Selo único do aquecimento automático, com atalho para Integrações.
    const badge = page.getByRole("link", {
      name: "Aquecimento automático: desligado — ligar em Integrações",
    });
    await expect(badge).toBeVisible();
    await expect(badge).toHaveAttribute("href", "/integracoes?i=automind");
    await expect(page.getByRole("link", { name: "Ajustar na Salvy" })).toHaveAttribute(
      "href",
      "/integracoes?i=salvy",
    );
    // Aquecer não aparece com o aquecimento automático desligado.
    await expect(page.getByRole("button", { name: "Aquecer", exact: true })).toHaveCount(0);

    // Nada de jargão técnico nem formulário manual de "pool".
    const body = await page.locator("main").first().innerText();
    expect(body).not.toMatch(/AUTOMIND_WARMUP_ENABLED|Pool de chips|Adicionar ao pool|Kill switch/);

    const overflow = await page.evaluate(
      () => document.documentElement.scrollWidth - document.documentElement.clientWidth,
    );
    expect(overflow, "rolagem lateral da página").toBeLessThanOrEqual(0);
    expect(errors).toEqual([]);
  });
}

test("Chips: com o aquecimento automático ligado, Aquecer abre a confirmação", async ({
  page,
}, testInfo) => {
  test.skip(testInfo.project.name !== "desktop-chromium", "Uma vez só.");
  await page.setViewportSize({ width: 375, height: 812 });
  await chipsFixture(page, { automindEnabled: true });
  await page.goto("/devices");
  await expect(page.getByText("Aquecimento automático: ligado")).toBeVisible({ timeout: 30_000 });
  await page.getByRole("button", { name: "Aquecer", exact: true }).click();
  await expect(page.getByRole("dialog")).toContainText("nenhuma mensagem dele vira lead");
  await page.getByRole("button", { name: "Cancelar" }).click();
  await expect(page.getByRole("dialog")).toHaveCount(0);
});

for (const old of ["/warmup", "/devices/plano"]) {
  test(`${old} abre a tela Chips`, async ({ page }, testInfo) => {
    test.skip(testInfo.project.name !== "desktop-chromium", "Uma vez só.");
    await chipsFixture(page, { automindEnabled: false });
    await page.goto(old);
    await expect(page.getByRole("heading", { name: "Chips", exact: true }).first()).toBeVisible({
      timeout: 30_000,
    });
  });
}
