import { expect, test, type Route } from "@playwright/test";

test.skip(
  process.env.VITE_USE_MOCKS !== "false" ||
    !["flow", "cruzeiro"].includes(process.env.VITE_TENANT_PROFILE ?? ""),
  "Executar com VITE_USE_MOCKS=false e perfil Flow ou Cruzeiro",
);

const testUserId = "11111111-2222-4333-8444-555555555555";
const testAccessToken = createTestJwt(testUserId);
const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, apikey, content-type, x-client-info, x-supabase-api-version",
  "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
  "Content-Type": "application/json",
};

function createTestJwt(subject: string): string {
  const now = Math.floor(Date.now() / 1000);
  const encode = (value: unknown) => Buffer.from(JSON.stringify(value)).toString("base64url");
  return [
    encode({ alg: "HS256", typ: "JWT" }),
    encode({
      aud: "authenticated",
      exp: now + 3600,
      iat: now,
      role: "authenticated",
      sub: subject,
    }),
    "test-signature",
  ].join(".");
}

const testUser = {
  id: testUserId,
  aud: "authenticated",
  role: "authenticated",
  email: "cnpj-test@example.invalid",
  app_metadata: { provider: "email", providers: ["email"] },
  user_metadata: { full_name: "CNPJ Teste" },
  created_at: "2026-10-01T00:00:00.000Z",
};

async function fulfillJson(route: Route, status: number, body: unknown) {
  await route.fulfill({ status, headers: corsHeaders, body: JSON.stringify(body) });
}

test("CNPJ autofill stays current through retry and includes the tenant in lookup and save requests", async ({
  page,
}) => {
  const supabaseUrl = process.env.VITE_SUPABASE_URL ?? "http://127.0.0.1:54321";
  const storageKey = `sb-${new URL(supabaseUrl).hostname.split(".")[0]}-auth-token`;
  const expiresAt = Math.floor(Date.now() / 1000) + 3600;
  const session = {
    access_token: testAccessToken,
    token_type: "bearer",
    expires_in: 3600,
    expires_at: expiresAt,
    refresh_token: "test-refresh-token",
    user: testUser,
  };

  await page.addInitScript(
    ({ key, authSession }) => {
      localStorage.setItem(key, JSON.stringify(authSession));
    },
    { key: storageKey, authSession: session },
  );

  await page.route(`${supabaseUrl}/rest/v1/**`, async (route) => {
    if (route.request().method() === "OPTIONS") {
      await route.fulfill({ status: 204, headers: corsHeaders });
      return;
    }
    const body = route.request().url().includes("platform_members")
      ? [{ profile_id: testUserId }]
      : [];
    await fulfillJson(route, 200, body);
  });
  await page.route(`${supabaseUrl}/auth/v1/**`, async (route) => {
    if (route.request().method() === "OPTIONS") {
      await route.fulfill({ status: 204, headers: corsHeaders });
      return;
    }
    await fulfillJson(route, 200, testUser);
  });

  const lookupRequests: Array<{
    body: Record<string, unknown>;
    authorization: string | undefined;
  }> = [];
  const pendingLookups: Array<{ route: Route; resume: () => void }> = [];
  await page.route(`${supabaseUrl}/functions/v1/gestor-company-lookup`, async (route) => {
    if (route.request().method() === "OPTIONS") {
      await route.fulfill({ status: 204, headers: corsHeaders });
      return;
    }

    lookupRequests.push({
      body: route.request().postDataJSON() as Record<string, unknown>,
      authorization: route.request().headers().authorization,
    });
    if (lookupRequests.length === 1) {
      await fulfillJson(route, 503, {
        error: { message: "Consulta temporariamente indisponível." },
      });
      return;
    }
    await new Promise<void>((resume) => pendingLookups.push({ route, resume }));
  });

  const savedOperations: Array<{
    body: Record<string, unknown>;
    authorization: string | undefined;
  }> = [];
  await page.route(`${supabaseUrl}/functions/v1/gestor-asset-operations`, async (route) => {
    if (route.request().method() === "OPTIONS") {
      await route.fulfill({ status: 204, headers: corsHeaders });
      return;
    }
    savedOperations.push({
      body: route.request().postDataJSON() as Record<string, unknown>,
      authorization: route.request().headers().authorization,
    });
    await fulfillJson(route, 200, { ok: true, result: { id: "asset-operation-test" } });
  });

  await page.goto("/operacoes/nova?tipo=property-lease");
  await expect(page.getByRole("heading", { name: "Nova locação de imóvel" })).toBeVisible();
  await page.getByLabel("Tipo de pessoa").selectOption("LEGAL_ENTITY");
  await page.getByLabel("Nome do imóvel").fill("Imóvel de teste público");
  await page.getByLabel("Rua").fill("Rua Teste");
  await page.getByLabel("Cidade").fill("Brasília");
  await page.getByLabel("Estado").fill("DF");
  await page.getByLabel("Celular / WhatsApp do devedor").fill("(61) 3333-4444");

  const cnpjInput = page.getByLabel("CNPJ", { exact: true });
  await cnpjInput.fill("33000167000101");
  await page.getByRole("button", { name: "Consultar CNPJ" }).click();
  await expect(page.getByRole("status")).toContainText("Consulta temporariamente indisponível.");
  await expect(page.getByLabel("Nome do imóvel")).toHaveValue("Imóvel de teste público");
  await expect(page.getByLabel("Rua")).toHaveValue("Rua Teste");
  await expect(page.getByLabel("Celular / WhatsApp do devedor")).toHaveValue("(61) 3333-4444");
  await expect(page.getByRole("button", { name: "Consultar CNPJ" })).toBeEnabled();

  await page.getByRole("button", { name: "Consultar CNPJ" }).click();
  await expect.poll(() => pendingLookups.length).toBe(1);
  await cnpjInput.fill("33000167000292");
  await page.getByRole("button", { name: "Consultar CNPJ" }).click();
  await expect.poll(() => pendingLookups.length).toBe(2);

  await fulfillJson(pendingLookups[1].route, 200, {
    data: {
      cnpj: "33000167000292",
      legal_name: "Petróleo Brasileiro S.A. — Filial de Teste",
      trade_name: "Petrobras Filial de Teste",
      registration_status: "ATIVA",
    },
    metadata: { authority: "YATTA_COFRE_CNPJ", freshness_class: "CURRENT" },
  });
  pendingLookups[1].resume();
  await expect(page.getByLabel("Razão social")).toHaveValue(
    "Petróleo Brasileiro S.A. — Filial de Teste",
  );
  await expect(page.getByLabel("Nome fantasia")).toHaveValue("Petrobras Filial de Teste");

  await fulfillJson(pendingLookups[0].route, 200, {
    data: {
      cnpj: "33000167000101",
      legal_name: "Resposta antiga que não deve prevalecer",
      trade_name: "Resposta antiga",
    },
    metadata: { authority: "YATTA_COFRE_CNPJ", freshness_class: "CURRENT" },
  });
  pendingLookups[0].resume();
  await expect(cnpjInput).toHaveValue("33000167000292");
  await expect(page.getByLabel("Razão social")).toHaveValue(
    "Petróleo Brasileiro S.A. — Filial de Teste",
  );
  await expect(page.getByLabel("Nome fantasia")).toHaveValue("Petrobras Filial de Teste");
  await expect(page.getByText("Resposta antiga que não deve prevalecer")).toHaveCount(0);

  await page.getByLabel("Aluguel mensal").fill("1.850,00");
  await page.getByLabel("Início").fill("2026-10-01");
  await page.getByLabel("Primeiro vencimento").fill("2026-11-10");
  await page.getByRole("button", { name: "Salvar" }).click();
  await expect.poll(() => savedOperations.length).toBe(1);

  const lookupBody = lookupRequests[1].body;
  const saveBody = savedOperations[0].body;
  const counterparty = saveBody.counterparty as Record<string, unknown>;
  const metadata = counterparty.metadata as Record<string, unknown>;
  const companyProfile = metadata.companyProfile as Record<string, unknown>;
  const profile = process.env.VITE_TENANT_PROFILE;

  expect(lookupBody).toMatchObject({
    tenantSlug: profile === "flow" ? "eva-flow" : "luto-cruzeiro",
    cnpj: "33000167000101",
    propertyMode: "NEW",
  });
  expect(lookupRequests.map((request) => request.body.cnpj)).toEqual([
    "33000167000101",
    "33000167000101",
    "33000167000292",
  ]);
  expect(lookupRequests[1].authorization).toBe(`Bearer ${testAccessToken}`);
  expect(saveBody).toMatchObject({
    action: "create-property-lease-bundle",
    tenantSlug: profile === "flow" ? "eva-flow" : "luto-cruzeiro",
    propertyMode: "NEW",
  });
  expect(counterparty).toMatchObject({
    mode: "NEW",
    partyType: "LEGAL_ENTITY",
    identifier: "33000167000292",
    displayName: "Petrobras Filial de Teste",
    legalName: "Petróleo Brasileiro S.A. — Filial de Teste",
  });
  expect(metadata).toMatchObject({
    companyProfileSource: "eva-public-data",
    companyProfileMetadata: { authority: "YATTA_COFRE_CNPJ" },
  });
  expect(companyProfile).not.toHaveProperty("cnpj");
  expect(savedOperations[0].authorization).toBe(`Bearer ${testAccessToken}`);
});
