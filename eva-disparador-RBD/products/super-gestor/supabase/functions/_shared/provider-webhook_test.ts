import { hmacSha256 } from "./hmac.ts";
import {
  createProviderWebhookHandler,
  isNonProductionEnvironment,
  MOBIMEDICAL_WEBHOOK,
  PAGLOG_WEBHOOK,
  resolveWebhookMode,
  SIGNATURE_WEBHOOK,
  type ProviderWebhookConfig,
  type ProviderWebhookDependencies,
} from "./provider-webhook.ts";

// Valores fictícios só para teste; nenhum é credencial real.
const LUTO = "1a2b3c4d-0000-4000-8000-000000000001";
const OUTRA = "1a2b3c4d-0000-4000-8000-000000000002";
const ENV_SECRET = "teste-segredo-ambiente";
const ORG_SECRET = "teste-segredo-empresa";

function assertEquals(actual: unknown, expected: unknown, message = "") {
  const left = JSON.stringify(actual);
  const right = JSON.stringify(expected);
  if (left !== right) throw new Error(`${message} esperado ${right}, recebido ${left}`);
}

function env(values: Record<string, string>) {
  return { get: (name: string) => values[name] };
}

type Persisted = Parameters<ProviderWebhookDependencies["persist"]>[0];

function setup(
  values: Record<string, string>,
  organizationSecrets: Record<string, string> = {},
  options: { secretError?: boolean } = {},
) {
  const persisted: Persisted[] = [];
  const dependencies: ProviderWebhookDependencies = {
    env: env(values),
    organizationSecret: (organizationId) => {
      if (options.secretError) return Promise.reject(new Error("falha"));
      return Promise.resolve(organizationSecrets[organizationId] ?? null);
    },
    persist: (input) => {
      persisted.push(input);
      return Promise.resolve({ duplicate: false });
    },
  };
  return { dependencies, persisted };
}

async function post(
  config: ProviderWebhookConfig,
  dependencies: ProviderWebhookDependencies,
  body: Record<string, unknown>,
  headers: Record<string, string> = {},
) {
  const handler = createProviderWebhookHandler(config, dependencies);
  return handler(
    new Request("https://teste.test/functions/v1/webhook", {
      method: "POST",
      headers: { "content-type": "application/json", ...headers },
      body: JSON.stringify(body),
    }),
  );
}

async function signed(secret: string, body: Record<string, unknown>) {
  return hmacSha256(secret, new TextEncoder().encode(JSON.stringify(body)));
}

const EVENT = {
  id: "evt-1",
  type: "BENEFICIARY_ACTIVE",
  beneficiaryId: "ben-1",
  organizationId: LUTO,
};

Deno.test("modo de mentira só fora de produção e quando ligado", () => {
  assertEquals(resolveWebhookMode(env({}), PAGLOG_WEBHOOK), "DISABLED", "sem modo");
  assertEquals(
    resolveWebhookMode(env({ PAGLOG_MODE: "fake" }), PAGLOG_WEBHOOK),
    "DISABLED",
    "fake sem APP_ENV conta como produção",
  );
  assertEquals(
    resolveWebhookMode(env({ PAGLOG_MODE: "fake", APP_ENV: "production" }), PAGLOG_WEBHOOK),
    "DISABLED",
    "fake em produção",
  );
  assertEquals(
    resolveWebhookMode(env({ PAGLOG_MODE: "fake", APP_ENV: "pilot" }), PAGLOG_WEBHOOK),
    "DISABLED",
    "fake em piloto",
  );
  assertEquals(
    resolveWebhookMode(env({ PAGLOG_MODE: "FAKE", APP_ENV: "staging" }), PAGLOG_WEBHOOK),
    "FAKE",
    "fake em testes",
  );
  assertEquals(
    resolveWebhookMode(env({ PAGLOG_MODE: "sandbox" }), PAGLOG_WEBHOOK),
    "SIGNED",
    "sandbox",
  );
  assertEquals(
    resolveWebhookMode(env({ PAGLOG_MODE: "qualquer" }), PAGLOG_WEBHOOK),
    "DISABLED",
    "valor desconhecido",
  );
  assertEquals(isNonProductionEnvironment("development"), true);
  assertEquals(isNonProductionEnvironment(undefined), false);
});

Deno.test("sem configuração o webhook recusa e não grava", async () => {
  for (const config of [PAGLOG_WEBHOOK, MOBIMEDICAL_WEBHOOK, SIGNATURE_WEBHOOK]) {
    const { dependencies, persisted } = setup({});
    const response = await post(config, dependencies, EVENT, { [config.fakeHeader]: "valid" });
    assertEquals(response.status, 503, `${config.provider} sem modo`);
    assertEquals(persisted.length, 0);
  }
});

Deno.test("cabeçalho fixo é recusado em produção", async () => {
  const { dependencies, persisted } = setup({
    MOBIMEDICAL_MODE: "fake",
    APP_ENV: "production",
  });
  const response = await post(MOBIMEDICAL_WEBHOOK, dependencies, EVENT, {
    "x-fake-mobimedical-signature": "valid",
  });
  assertEquals(response.status, 503);
  assertEquals(persisted.length, 0);
});

Deno.test("cabeçalho fixo vale em testes", async () => {
  const { dependencies, persisted } = setup({ SIGNATURE_MODE: "fake", APP_ENV: "staging" });
  const body = { id: "evt-2", type: "ENVELOPE_SIGNED", envelopeId: "env-1", organizationId: LUTO };
  const ok = await post(SIGNATURE_WEBHOOK, dependencies, body, { "x-fake-signature": "valid" });
  assertEquals(ok.status, 202);
  assertEquals(persisted[0]?.aggregateExternalId, "env-1");
  const bad = await post(SIGNATURE_WEBHOOK, dependencies, body, { "x-fake-signature": "x" });
  assertEquals(bad.status, 401);
});

Deno.test("modo real sem segredo recusa", async () => {
  const { dependencies, persisted } = setup({ PAGLOG_MODE: "production" });
  const body = { id: "evt-3", type: "CHARGE_PAID", chargeId: "c-1" };
  const response = await post(PAGLOG_WEBHOOK, dependencies, body, {
    "x-paglog-signature": await signed("qualquer", body),
  });
  assertEquals(response.status, 503);
  assertEquals(persisted.length, 0);
});

Deno.test("modo real aceita HMAC do ambiente e recusa assinatura errada", async () => {
  const { dependencies, persisted } = setup({
    PAGLOG_MODE: "production",
    PAGLOG_WEBHOOK_SECRET: ENV_SECRET,
  });
  const body = { id: "evt-4", type: "CHARGE_PAID", chargeId: "c-1" };
  const ok = await post(PAGLOG_WEBHOOK, dependencies, body, {
    "x-paglog-signature": await signed(ENV_SECRET, body),
  });
  assertEquals(ok.status, 202);
  assertEquals(persisted.length, 1);
  const bad = await post(PAGLOG_WEBHOOK, dependencies, body, {
    "x-paglog-signature": await signed("outro", body),
  });
  assertEquals(bad.status, 401);
  const missing = await post(PAGLOG_WEBHOOK, dependencies, body, {
    "x-fake-paglog-signature": "valid",
  });
  assertEquals(missing.status, 401, "cabeçalho fixo não vale em modo real");
  assertEquals(persisted.length, 1);
});

Deno.test("segredo da empresa substitui o do ambiente", async () => {
  const { dependencies, persisted } = setup(
    { MOBIMEDICAL_MODE: "production", MOBIMEDICAL_WEBHOOK_SECRET: ENV_SECRET },
    { [LUTO]: ORG_SECRET },
  );
  const withEnvSecret = await post(MOBIMEDICAL_WEBHOOK, dependencies, EVENT, {
    "x-mobimedical-signature": await signed(ENV_SECRET, EVENT),
  });
  assertEquals(
    withEnvSecret.status,
    401,
    "segredo do ambiente não vale para empresa com segredo próprio",
  );
  const withOrgSecret = await post(MOBIMEDICAL_WEBHOOK, dependencies, EVENT, {
    "x-mobimedical-signature": await signed(ORG_SECRET, EVENT),
  });
  assertEquals(withOrgSecret.status, 202);
  assertEquals(persisted[0]?.organizationId, LUTO);

  const other = { ...EVENT, id: "evt-5", organizationId: OUTRA };
  const otherWithOrgSecret = await post(MOBIMEDICAL_WEBHOOK, dependencies, other, {
    "x-mobimedical-signature": await signed(ORG_SECRET, other),
  });
  assertEquals(otherWithOrgSecret.status, 401, "segredo de uma empresa não serve para outra");
});

Deno.test("falha ao ler o segredo da empresa recusa", async () => {
  const { dependencies, persisted } = setup(
    { SIGNATURE_MODE: "production", SIGNATURE_WEBHOOK_SECRET: ENV_SECRET },
    {},
    { secretError: true },
  );
  const body = { id: "evt-6", type: "ENVELOPE_SIGNED", envelopeId: "env-2", organizationId: LUTO };
  const response = await post(SIGNATURE_WEBHOOK, dependencies, body, {
    "x-signature-provider-signature": await signed(ENV_SECRET, body),
  });
  assertEquals(response.status, 503);
  assertEquals(persisted.length, 0);
});

Deno.test("evento sem id ou com empresa inválida é recusado", async () => {
  const { dependencies, persisted } = setup({ PAGLOG_MODE: "fake", APP_ENV: "test" });
  const noId = await post(
    PAGLOG_WEBHOOK,
    dependencies,
    { type: "X" },
    {
      "x-fake-paglog-signature": "valid",
    },
  );
  assertEquals(noId.status, 422);
  const badOrg = await post(
    PAGLOG_WEBHOOK,
    dependencies,
    { id: "e", type: "X", organizationId: "luto" },
    { "x-fake-paglog-signature": "valid" },
  );
  assertEquals(badOrg.status, 422);
  assertEquals(persisted.length, 0);
});

Deno.test("só POST", async () => {
  const { dependencies } = setup({ PAGLOG_MODE: "fake", APP_ENV: "test" });
  const handler = createProviderWebhookHandler(PAGLOG_WEBHOOK, dependencies);
  const response = await handler(new Request("https://teste.test/x", { method: "GET" }));
  assertEquals(response.status, 405);
});
