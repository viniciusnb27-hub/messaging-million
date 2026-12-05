import { AsaasError, type AsaasWebhookInput } from "../_shared/gestor/asaas-client.ts";
import {
  handleOrgSetup,
  type OrgSetupAccess,
  type OrgSetupDeps,
  parseOrgSetupRequest,
} from "./core.ts";

function assertEquals<T>(actual: T, expected: T): void {
  if (JSON.stringify(actual) !== JSON.stringify(expected)) {
    throw new Error(`expected ${JSON.stringify(expected)}, received ${JSON.stringify(actual)}`);
  }
}

function assert(condition: unknown, message: string): void {
  if (!condition) throw new Error(message);
}

const ORG = "11111111-1111-4111-8111-111111111111";
const KEY = "$aact_hmlg_000000000000000000000000chave-ficticia";
const TOKEN = "f".repeat(64);

function setup(overrides: Partial<OrgSetupDeps> = {}, access: Partial<OrgSetupAccess> = {}) {
  const calls: string[] = [];
  const webhooks: AsaasWebhookInput[] = [];
  const recorded: Array<{
    ok?: boolean;
    code?: string | null;
    webhookId?: string;
    token?: string;
  }> = [];
  const deps: OrgSetupDeps = {
    flagEnabled: () => Promise.resolve(true),
    checkAccess: () =>
      Promise.resolve({
        allowed: true,
        asaasEnvironment: "SANDBOX",
        asaasKeyConfigured: true,
        asaasConnectionStatus: "OK",
        instanceOpen: true,
        ...access,
      }),
    credentials: () => Promise.resolve({ apiKey: KEY, environment: "SANDBOX" }),
    asaas: () => ({
      checkConnection: () => {
        calls.push("checkConnection");
        return Promise.resolve();
      },
      upsertWebhook: (input) => {
        calls.push("upsertWebhook");
        webhooks.push(input);
        return Promise.resolve({ id: "wh_123", created: true });
      },
    }),
    recordTest: (_org, ok, code) => {
      recorded.push({ ok, code });
      return Promise.resolve();
    },
    recordWebhook: (_org, webhookId, token) => {
      recorded.push({ webhookId, token });
      return Promise.resolve();
    },
    generateToken: () => TOKEN,
    webhookUrl: "https://exemplo.supabase.co/functions/v1/gestor-asaas-webhook",
    ...overrides,
  };
  return { deps, calls, webhooks, recorded };
}

Deno.test("pedido inválido é recusado sem tocar no Asaas", async () => {
  const { deps, calls } = setup();
  assertEquals((await handleOrgSetup(deps, { organizationId: "x", action: "test" })).status, 400);
  assertEquals((await handleOrgSetup(deps, { organizationId: ORG, action: "delete" })).status, 400);
  assertEquals(calls.length, 0);
  assertEquals(parseOrgSetupRequest(null), null);
});

Deno.test("flag desligada: nada sai para o Asaas", async () => {
  const { deps, calls } = setup({ flagEnabled: () => Promise.resolve(false) });
  const result = await handleOrgSetup(deps, { organizationId: ORG, action: "test" });
  assertEquals(result.status, 503);
  assertEquals(calls.length, 0);
});

Deno.test("papel negado no banco (42501) vira 403", async () => {
  const denied = Object.assign(new Error("Organization owner or platform admin required"), {
    code: "42501",
  });
  const { deps, calls } = setup({ checkAccess: () => Promise.reject(denied) });
  const result = await handleOrgSetup(deps, { organizationId: ORG, action: "test" });
  assertEquals(result.status, 403);
  assertEquals(calls.length, 0);
});

Deno.test("produção fica travada neste trem", async () => {
  const { deps, calls } = setup({}, { asaasEnvironment: "PRODUCTION" });
  const result = await handleOrgSetup(deps, { organizationId: ORG, action: "test" });
  assertEquals(result.status, 409);
  assertEquals((result.body.error as { code: string }).code, "asaas_production_locked");
  assertEquals(calls.length, 0);
});

Deno.test("teste de conexão registra OK e não devolve a chave", async () => {
  const { deps, calls, recorded } = setup();
  const result = await handleOrgSetup(deps, { organizationId: ORG, action: "test" });
  assertEquals(result.status, 200);
  assertEquals(result.body, { ok: true, asaasConnectionStatus: "OK" });
  assertEquals(calls, ["checkConnection"]);
  assertEquals(recorded, [{ ok: true, code: null }]);
  assert(!JSON.stringify(result).includes(KEY), "a chave não pode sair na resposta");
});

Deno.test("chave recusada pelo Asaas registra FAILED com código", async () => {
  const { deps, recorded } = setup({
    asaas: () => ({
      checkConnection: () =>
        Promise.reject(new AsaasError("asaas_unauthorized", "recusou", 401, false)),
      upsertWebhook: () => Promise.reject(new Error("não deveria")),
    }),
  });
  const result = await handleOrgSetup(deps, { organizationId: ORG, action: "test" });
  assertEquals(result.body, {
    ok: false,
    asaasConnectionStatus: "FAILED",
    errorCode: "asaas_unauthorized",
  });
  assertEquals(recorded, [{ ok: false, code: "asaas_unauthorized" }]);
});

Deno.test("webhook exige teste OK e e-mail", async () => {
  const untested = setup({}, { asaasConnectionStatus: "UNTESTED" });
  const r1 = await handleOrgSetup(untested.deps, {
    organizationId: ORG,
    action: "register_webhook",
    notificationEmail: "financeiro@exemplo.test",
  });
  assertEquals((r1.body.error as { code: string }).code, "asaas_connection_not_tested");
  const noEmail = setup();
  const r2 = await handleOrgSetup(noEmail.deps, {
    organizationId: ORG,
    action: "register_webhook",
  });
  assertEquals((r2.body.error as { code: string }).code, "asaas_webhook_email_invalid");
  assertEquals(untested.calls.length + noEmail.calls.length, 0);
});

Deno.test("registro do webhook usa token gerado no servidor e não o devolve", async () => {
  const { deps, webhooks, recorded } = setup();
  const result = await handleOrgSetup(deps, {
    organizationId: ORG,
    action: "register_webhook",
    notificationEmail: "financeiro@exemplo.test",
  });
  assertEquals(result.status, 200);
  assertEquals(result.body, { registered: true, created: true });
  assertEquals(webhooks[0]?.authToken, TOKEN);
  assertEquals(webhooks[0]?.url, "https://exemplo.supabase.co/functions/v1/gestor-asaas-webhook");
  assertEquals(recorded, [{ webhookId: "wh_123", token: TOKEN }]);
  assert(!JSON.stringify(result).includes(TOKEN), "o token não pode sair na resposta");
});
