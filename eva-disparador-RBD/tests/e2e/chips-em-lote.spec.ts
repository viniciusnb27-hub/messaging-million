import { expect, test } from "./network-guard";
import type { Page } from "./network-guard";
import { EMPRESA, SUPABASE, asDiretoria } from "./diretoria-fixture";

// Chips em lote na tela Chips (/devices), com dados sintéticos: "Adicionar vários", fila de QR em
// tela cheia (avança sozinha, pula, conta "X de N conectados") e as ações em massa com
// confirmação. No celular (375px) a tela só acompanha: nenhum botão de operar em lote.
test.use({ bypassCSP: true });

const now = Date.now();
const iso = (offsetMs = 0) => new Date(now + offsetMs).toISOString();

const QR =
  "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==";

const BASE = {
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

type Row = typeof BASE & {
  id: string;
  name: string;
  instance_name: string;
  status: string;
  phone_number: string | null;
};

const row = (id: string, name: string, status: string, phone: string | null): Row => ({
  ...BASE,
  id,
  name,
  instance_name: id,
  status,
  phone_number: phone,
});

const automindState = {
  status: "enrolled",
  lastOperation: "enroll",
  lastTrigger: null,
  errorCode: null,
  enrolledAt: iso(-8 * 86_400_000),
  removedAt: null,
  stale: false,
  daysInWarmup: 7,
  requiredDays: 7,
  released: false,
  score: 90,
  ready: true,
  connected: true,
  healthScore: 1,
  failureStreak: 0,
};

const WARMUP = {
  mechanism: "automind",
  enabled: true,
  requiredDays: 7,
  budgetConfigured: true,
  ownerCanManage: true,
  automindEnabled: true,
  automindGate: null,
  pool: [
    {
      memberId: "m1",
      deviceId: "d-pronto",
      deviceName: "Chip 02",
      persona: "Ana",
      active: true,
      status: "connected",
      phoneSuffix: "0002",
      provider: "uazapi",
      inSalesRotation: false,
      automind: automindState,
    },
  ],
  candidates: [{ deviceId: "d-novo", name: "Chip 03", status: "connected", phoneSuffix: "0003" }],
};

const POOL = {
  empresaId: EMPRESA.id,
  enabled: true,
  ownerCanManage: true,
  settings: {},
  chips: [],
};

type Fixture = {
  calls: { fn: string; body: Record<string, unknown> }[];
  /** Quantos chips já conectaram na fila (cada consulta de status conecta o da vez). */
  connectNext: () => void;
};

async function lotFixture(page: Page): Promise<Fixture> {
  await asDiretoria(page);
  const devices: Row[] = [
    row("d-vende", "Chip 01", "connected", "5541999990001"),
    row("d-pronto", "Chip 02", "connected", "5541999990002"),
    row("d-novo", "Chip 03", "connected", "5541999990003"),
    row("d-off1", "Chip 04", "disconnected", null),
    row("d-off2", "Chip 05", "disconnected", null),
  ];
  const calls: Fixture["calls"] = [];
  let createdCount = 0;
  const json = (body: unknown, status = 200) => ({
    status,
    contentType: "application/json",
    body: JSON.stringify(body),
  });
  // Conexão simulada: o chip que está na fila conecta na próxima consulta de status.
  let connectOnNextStatus = false;
  const statusRequests: string[] = [];

  await page.route("**/*", async (route) => {
    const request = route.request();
    const url = request.url();
    if (!url.startsWith(SUPABASE)) return route.fallback();
    if (url.includes("/rest/v1/devices")) return route.fulfill(json(devices));
    if (url.includes("/rest/v1/device_empresa_assignments")) {
      return route.fulfill(
        json(
          devices.map((d) => ({
            device_id: d.id,
            product_key: d.id === "d-vende" ? "MOBIMEDICAL" : null,
          })),
        ),
      );
    }
    if (url.includes("/rest/v1/rpc/eva_chip_pool_overview")) return route.fulfill(json(POOL));
    if (url.includes("/rest/v1/rpc/eva_set_device_product")) {
      calls.push({ fn: "eva_set_device_product", body: request.postDataJSON() ?? {} });
      return route.fulfill(json({}));
    }
    if (url.includes("/functions/v1/automind-warmup")) {
      const body = (request.postDataJSON() ?? {}) as Record<string, unknown>;
      calls.push({ fn: "automind-warmup", body });
      if (body.action === "enroll_many") {
        const ids = (body.deviceIds as string[]) ?? [];
        return route.fulfill(
          json({
            results: ids.map((deviceId) => ({
              deviceId,
              ok: true,
              automind: { operation: "enroll", called: true, status: "enrolled", code: null },
            })),
          }),
        );
      }
      if (body.action === "pool_set") return route.fulfill(json({ member: {}, automind: null }));
      if (body.action === "release") return route.fulfill(json({ state: automindState }));
      return route.fulfill(json(WARMUP));
    }
    if (url.includes("/functions/v1/device-create-instance")) {
      const body = (request.postDataJSON() ?? {}) as { name: string };
      calls.push({ fn: "device-create-instance", body });
      createdCount += 1;
      const id = `d-novo-lote-${createdCount}`;
      devices.push(row(id, body.name, "connecting", null));
      return route.fulfill(json({ device: { id, name: body.name, status: "connecting" } }));
    }
    if (url.includes("/functions/v1/device-connect")) {
      return route.fulfill(json({ status: "connecting", qr_code: QR }));
    }
    if (url.includes("/functions/v1/device-status")) {
      const body = (request.postDataJSON() ?? {}) as { device_id: string };
      statusRequests.push(body.device_id);
      const target = devices.find((d) => d.id === body.device_id);
      if (target && connectOnNextStatus) {
        target.status = "connected";
        target.phone_number = "5541999991111";
        return route.fulfill(json({ status: "connected", phone_number: target.phone_number }));
      }
      return route.fulfill(json({ status: "connecting" }));
    }
    return route.fallback();
  });

  return {
    calls,
    connectNext: () => {
      connectOnNextStatus = true;
    },
  };
}

const heading = (page: Page) => page.getByRole("heading", { name: "Chips", exact: true }).first();

test("Chips em lote no computador: barra com contagem e aquecer todos com confirmação", async ({
  page,
}, testInfo) => {
  test.skip(testInfo.project.name !== "desktop-chromium", "O tamanho é definido aqui.");
  await page.setViewportSize({ width: 1440, height: 900 });
  const fixture = await lotFixture(page);
  await page.goto("/devices");
  await expect(heading(page)).toBeVisible({ timeout: 30_000 });

  // 4 chips ainda sem MobiMedical (o Chip 01 já tem), 1 pronto para aquecer, 1 para liberar.
  await expect(page.getByRole("button", { name: /Atribuir à MobiMedical \(4\)/ })).toBeVisible();
  await expect(page.getByRole("button", { name: /Aquecer todos \(1\)/ })).toBeVisible();
  await expect(page.getByRole("button", { name: /Liberar todos para venda \(1\)/ })).toBeVisible();
  await expect(page.getByRole("button", { name: /Conectar em fila \(2\)/ })).toBeVisible();

  // Nada acontece antes de confirmar.
  await page.getByRole("button", { name: /Aquecer todos \(1\)/ }).click();
  await expect(page.getByRole("dialog")).toContainText("nenhuma mensagem deles vira lead");
  expect(
    fixture.calls.filter((c) => c.fn === "automind-warmup" && c.body.action !== "overview"),
  ).toHaveLength(0);
  await page
    .getByRole("button", { name: /^Aquecer todos \(1\)$/ })
    .last()
    .click();
  await expect(page.getByRole("dialog")).toContainText("1 chips enviados ao aquecimento.", {
    timeout: 15_000,
  });
  const enrollMany = fixture.calls.find(
    (c) => c.fn === "automind-warmup" && c.body.action === "enroll_many",
  );
  expect(enrollMany?.body.deviceIds).toEqual(["d-novo"]);
  await page.getByRole("button", { name: "Fechar", exact: true }).first().click();

  // Atribuir à MobiMedical: confirma e chama o servidor uma vez por chip elegível.
  await page.getByRole("button", { name: /Atribuir à MobiMedical \(4\)/ }).click();
  await page
    .getByRole("button", { name: /^Atribuir à MobiMedical \(4\)$/ })
    .last()
    .click();
  await expect(page.getByRole("dialog")).toContainText("4 chips atribuídos.", { timeout: 15_000 });
  expect(fixture.calls.filter((c) => c.fn === "eva_set_device_product")).toHaveLength(4);
  await page.getByRole("button", { name: "Fechar", exact: true }).first().click();
});

test("Fila de QR: um por vez em tela cheia, pula e avança sozinha ao conectar", async ({
  page,
}, testInfo) => {
  test.skip(testInfo.project.name !== "desktop-chromium", "O tamanho é definido aqui.");
  await page.setViewportSize({ width: 1440, height: 900 });
  const fixture = await lotFixture(page);
  await page.goto("/devices");
  await expect(heading(page)).toBeVisible({ timeout: 30_000 });

  await page.getByRole("button", { name: /Conectar em fila \(2\)/ }).click();
  await page.getByRole("button", { name: /Começar a fila/ }).click();

  const queue = page.getByRole("dialog", { name: "Fila de QR" });
  await expect(queue).toBeVisible();
  await expect(queue).toContainText("0 de 2 conectados");
  await expect(queue.getByRole("img", { name: /QR Code para conectar/ })).toBeVisible();
  const first = await queue.locator("p.text-4xl").innerText();

  // Pular manda o chip para o fim: aparece o outro.
  await queue.getByRole("button", { name: "Pular" }).click();
  const second = await queue.locator("p.text-4xl").innerText();
  expect(second).not.toEqual(first);

  // Conecta o da tela: a fila avança sozinha, sem clique.
  fixture.connectNext();
  await expect(queue).toContainText("1 de 2 conectados", { timeout: 20_000 });
  await expect(queue).toContainText("2 de 2 conectados", { timeout: 20_000 });
  await expect(queue).toContainText("Todos os chips conectados");
  await queue.getByRole("button", { name: "Concluir" }).click();
  await expect(queue).toHaveCount(0);
});

test("Adicionar vários: cria o lote com prefixo e oferece a fila de QR", async ({
  page,
}, testInfo) => {
  test.skip(testInfo.project.name !== "desktop-chromium", "O tamanho é definido aqui.");
  await page.setViewportSize({ width: 1440, height: 900 });
  const fixture = await lotFixture(page);
  await page.goto("/devices");
  await expect(heading(page)).toBeVisible({ timeout: 30_000 });

  await page.getByRole("button", { name: "Adicionar vários" }).click();
  const dialog = page.getByRole("dialog");
  await dialog.getByLabel("Prefixo do nome").fill("Chip");
  await dialog.getByLabel("Primeiro número").fill("010");
  await dialog.getByLabel("Quantidade").fill("3");
  await expect(dialog).toContainText("Chip010 … Chip012");
  await dialog.getByRole("button", { name: "Criar 3 chips" }).click();

  await expect(dialog).toContainText("3 de 3 chips criados.", { timeout: 30_000 });
  const created = fixture.calls.filter((c) => c.fn === "device-create-instance");
  expect(created.map((c) => c.body.name)).toEqual(["Chip010", "Chip011", "Chip012"]);
  expect(created[0].body).toMatchObject({ provider: "uazapi", empresa_id: EMPRESA.id });
  expect(fixture.calls.filter((c) => c.fn === "eva_set_device_product")).toHaveLength(3);

  await dialog.getByRole("button", { name: "Conectar agora (fila de QR)" }).click();
  const queue = page.getByRole("dialog", { name: "Fila de QR" });
  await expect(queue).toContainText("0 de 3 conectados");
  await expect(queue.locator("p.text-4xl")).toHaveText("Chip010");
});

test("Chips em lote no celular (375px): só acompanhar, sem operar em lote", async ({
  page,
}, testInfo) => {
  test.skip(testInfo.project.name !== "desktop-chromium", "O tamanho é definido aqui.");
  await page.setViewportSize({ width: 375, height: 812 });
  const errors: string[] = [];
  page.on("pageerror", (error) => errors.push(`${error.name}: ${error.message}`));
  await lotFixture(page);
  await page.goto("/devices");
  await expect(heading(page)).toBeVisible({ timeout: 30_000 });

  await expect(page.getByRole("button", { name: "Adicionar vários" })).toBeHidden();
  await expect(page.getByRole("button", { name: /Aquecer todos/ })).toBeHidden();
  await expect(page.getByRole("button", { name: /Conectar em fila/ })).toBeHidden();
  await expect(page.getByText("abra a Eva no computador")).toBeVisible();
  // O acompanhamento continua: o estado de cada chip aparece.
  await expect(page.getByText("Desconectado — reconectar").first()).toBeVisible();

  const overflow = await page.evaluate(
    () => document.documentElement.scrollWidth - document.documentElement.clientWidth,
  );
  expect(overflow, "rolagem lateral da página").toBeLessThanOrEqual(0);
  expect(errors).toEqual([]);
});
