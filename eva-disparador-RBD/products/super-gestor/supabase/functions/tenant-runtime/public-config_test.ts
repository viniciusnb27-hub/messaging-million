import {
  createTenantRuntimeHandler,
  normalizeHostname,
  publicTenantConfig,
  PUBLIC_INTEGRATION_MODE,
  type TenantRow,
} from "./public-config.ts";

function assertEquals(actual: unknown, expected: unknown, message = "") {
  const left = JSON.stringify(actual);
  const right = JSON.stringify(expected);
  if (left !== right) throw new Error(`${message} esperado ${right}, recebido ${left}`);
}

function assert(condition: unknown, message: string) {
  if (!condition) throw new Error(message);
}

// Tenants fictícios no formato de tenants/*.json (CNPJ e e-mails inventados).
const luto: Record<string, unknown> = {
  schemaVersion: 1,
  slug: "luto-cruzeiro",
  product: {
    code: "YATTA_GESTOR_NEGOCIOS",
    planCode: "BUSINESS_VERTICAL",
    verticalTemplateCode: "FUNERAL_TELEMEDICINE_V1",
    releaseChannel: "pilot",
    commercialProductCode: "CRUZEIRO_LIFE",
    commercialProductName: "Cruzeiro Life",
  },
  organization: {
    legalName: "FUNERARIA FICTICIA LTDA-ME",
    tradeName: "Luto Cruzeiro do Sul",
    taxId: "11.222.333/0001-81",
    timezone: "America/Sao_Paulo",
    locale: "pt-BR",
    currency: "BRL",
  },
  units: [{ code: "MATRIZ", name: "Unidade Principal", timezone: "America/Sao_Paulo" }],
  branding: {
    productName: "Cruzeiro Life — Gestão de Benefícios",
    shortName: "Cruzeiro Life",
    primaryColor: "#101A2E",
    secondaryColor: "#3156D3",
    accentColor: "#B89245",
    backgroundColor: "#F4F6FA",
    supportEmail: "suporte@exemplo.test",
  },
  domains: [
    { hostname: "gestao.lutocruzeirodosul.com.br", kind: "APP", primary: true },
    { hostname: "cliente.lutocruzeirodosul.com.br", kind: "PORTAL", primary: true },
    { hostname: "cadastro.lutocruzeirodosul.com.br", kind: "ONBOARDING", primary: true },
  ],
  modules: [
    "dashboard",
    "telemedicine",
    "funeral_assistance",
    "property_leases",
    "public_onboarding",
  ],
  integrations: {
    eva: { mode: "SANDBOX", enabled: true },
    paglog: { mode: "PRODUCTION", enabled: true },
    mobimedical: { mode: "PRODUCTION", enabled: true },
    signature: { mode: "SANDBOX", enabled: true },
  },
  businessConfig: {
    productionSalesBlocked: true,
    pricingApproved: false,
    splitApproved: false,
    commissionApproved: false,
    legalDocumentsApproved: false,
    migrationApproved: false,
    notes: ["nota interna de negócio"],
  },
  initialAdmin: { email: "admin@exemplo.test", fullName: "Administrador Ficticio" },
  metadata: { firstCustomer: true, employeesApprox: 30 },
  publicPaymentPortal: {
    enabled: true,
    requireOtp: true,
    lookupIdentifiers: ["CPF"],
    allowedMethods: ["PIX", "BOLETO"],
    tokenMinutes: 15,
    maxAttempts: 5,
  },
};

const celomar: Record<string, unknown> = {
  ...luto,
  slug: "celomar-patrimonio",
  organization: {
    legalName: "LOCADORA FICTICIA LTDA",
    tradeName: "Celomar",
    taxId: "22.333.444/0001-05",
  },
  domains: [{ hostname: "gestao.celomar.yatta.app.br", kind: "APP", primary: true }],
  modules: ["dashboard", "vehicle_sales", "vehicle_rentals", "property_leases"],
  integrations: {
    asaas: { mode: "SANDBOX", enabled: true },
    eva: { mode: "FAKE", enabled: false },
    paglog: { mode: "FAKE", enabled: true },
    mobimedical: { mode: "FAKE", enabled: false },
    signature: { mode: "FAKE", enabled: true },
  },
  metadata: {
    focus: "veiculos",
    chargeTermsDefaults: { lateFeePercent: "exemplo" },
    pendingDefinitions: ["interno"],
    revisedBy: "interno",
  },
};

Deno.test("configuração pública da Luto não leva dados internos", () => {
  const result = publicTenantConfig(luto);
  const text = JSON.stringify(result);
  assertEquals(result.initialAdmin, undefined, "administrador");
  assert(!text.includes("11.222.333"), "CNPJ não pode sair");
  assert(!text.includes("FUNERARIA FICTICIA"), "razão social não pode sair");
  assert(!text.includes("admin@"), "e-mail do administrador não pode sair");
  assert(!text.includes("PRODUCTION") && !text.includes("SANDBOX"), "modos reais não podem sair");
  assertEquals((result.businessConfig as Record<string, unknown>).notes, [], "notas");
  assertEquals(result.metadata, {}, "metadata interna da Luto");
  assertEquals(result.runtime, undefined, "ids internos");
  for (const value of Object.values(result.integrations as Record<string, { mode: string }>)) {
    assertEquals(value.mode, PUBLIC_INTEGRATION_MODE, "modo real não sai");
  }
  const organization = result.organization as Record<string, unknown>;
  assertEquals(organization.taxId, undefined, "taxId");
  assertEquals(organization.legalName, "Luto Cruzeiro do Sul", "legalName vira nome fantasia");
});

Deno.test("configuração pública mantém o que a tela usa", () => {
  const result = publicTenantConfig(luto);
  assertEquals(result.slug, "luto-cruzeiro");
  assertEquals(result.modules, luto.modules, "módulos");
  assertEquals(result.domains, luto.domains, "domínios públicos");
  assertEquals(
    (result.branding as Record<string, unknown>).primaryColor,
    (luto.branding as Record<string, unknown>).primaryColor,
    "cores",
  );
  assertEquals(
    (result.product as Record<string, unknown>).commercialProductCode,
    "CRUZEIRO_LIFE",
    "produto comercial",
  );
  assertEquals(
    (result.integrations as Record<string, { enabled: boolean }>).mobimedical.enabled,
    true,
    "ligado/desligado continua",
  );
  assertEquals(result.publicPaymentPortal, luto.publicPaymentPortal, "portal de segunda via");
});

Deno.test("Celomar continua com o que a tela dele lê", () => {
  const result = publicTenantConfig(celomar);
  const integrations = result.integrations as Record<string, { enabled: boolean }>;
  assertEquals(integrations.asaas?.enabled, true, "Asaas ligado");
  assertEquals(integrations.mobimedical?.enabled, false, "telemedicina desligada");
  assertEquals(result.modules, celomar.modules, "módulos");
  const metadata = result.metadata as Record<string, unknown>;
  assertEquals(metadata.focus, (celomar.metadata as Record<string, unknown>).focus, "focus");
  assertEquals(metadata.chargeTermsDefaults, { lateFeePercent: "exemplo" }, "condições sugeridas");
  assertEquals(metadata.pendingDefinitions, undefined, "pendências internas não saem");
  assertEquals(metadata.revisedBy, undefined, "revisor não sai");
});

Deno.test("hostname é normalizado", () => {
  assertEquals(normalizeHostname("https://Cadastro.Exemplo.test:8443"), "cadastro.exemplo.test");
  assertEquals(normalizeHostname("gestao.exemplo.test."), "gestao.exemplo.test");
  assertEquals(normalizeHostname("x/../y"), null);
  assertEquals(normalizeHostname(""), null);
});

function deps(rows: TenantRow[]) {
  const calls: string[] = [];
  return {
    calls,
    dependencies: {
      findActiveTenantsByHostname: (hostname: string) => {
        calls.push(`host:${hostname}`);
        return Promise.resolve(rows);
      },
      findActiveTenantBySlug: (slug: string) => {
        calls.push(`slug:${slug}`);
        return Promise.resolve(rows.find((row) => row.slug === slug) ?? null);
      },
    },
  };
}

const rows: TenantRow[] = [
  { slug: "luto-cruzeiro", config: luto },
  { slug: "celomar-patrimonio", config: celomar },
];

async function get(
  handler: (request: Request) => Promise<Response>,
  query: string,
  headers: Record<string, string> = {},
) {
  const response = await handler(
    new Request(`https://projeto.test/functions/v1/tenant-runtime?${query}`, { headers }),
  );
  return {
    status: response.status,
    headers: response.headers,
    body: (await response.json()) as Record<string, unknown>,
  };
}

Deno.test("o domínio de quem chama decide o tenant, não o slug", async () => {
  const { dependencies } = deps(rows);
  const handler = createTenantRuntimeHandler(dependencies);
  const result = await get(handler, "slug=luto-cruzeiro", {
    origin: "https://gestao.celomar.yatta.app.br",
  });
  assertEquals(result.status, 200);
  assertEquals(result.body.slug, "celomar-patrimonio", "Origin do Celomar devolve o Celomar");
  assertEquals(result.headers.get("vary"), "Origin", "cache separado por Origin");

  const byParam = await get(
    handler,
    "slug=celomar-patrimonio&hostname=cliente.lutocruzeirodosul.com.br",
  );
  assertEquals(byParam.body.slug, "luto-cruzeiro", "hostname cadastrado vence o slug");
});

Deno.test("domínio não cadastrado cai no slug (testes e Celomar)", async () => {
  const { dependencies, calls } = deps(rows);
  const handler = createTenantRuntimeHandler(dependencies);
  const result = await get(handler, "slug=celomar-patrimonio", {
    origin: "https://celomar-teste.yattatecnologia.com",
  });
  assertEquals(result.status, 200);
  assertEquals(result.body.slug, "celomar-patrimonio");
  assertEquals(calls, ["host:celomar-teste.yattatecnologia.com", "slug:celomar-patrimonio"]);
  assertEquals(result.body.initialAdmin, undefined);
});

Deno.test("sem tenant ou com entrada inválida", async () => {
  const { dependencies } = deps(rows);
  const handler = createTenantRuntimeHandler(dependencies);
  assertEquals((await get(handler, "slug=nao-existe")).status, 404);
  assertEquals((await get(handler, "")).status, 422);
  assertEquals((await get(handler, "slug=../../x")).status, 422);
});

Deno.test("erro do banco não vaza detalhe", async () => {
  const handler = createTenantRuntimeHandler({
    findActiveTenantsByHostname: () => Promise.reject(new Error("relation secreta")),
    findActiveTenantBySlug: () => Promise.reject(new Error("relation secreta")),
  });
  const result = await get(handler, "slug=luto-cruzeiro");
  assertEquals(result.status, 500);
  assert(!JSON.stringify(result.body).includes("secreta"), "mensagem interna vazou");
});
