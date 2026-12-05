import { createHealthHandler, type IntegrationHealthRow } from "./handler.ts";

// Valores fictícios só para teste.
const SECRET = "teste-segredo-health";

function assertEquals(actual: unknown, expected: unknown, message = "") {
  const left = JSON.stringify(actual);
  const right = JSON.stringify(expected);
  if (left !== right) throw new Error(`${message} esperado ${right}, recebido ${left}`);
}

const rows: IntegrationHealthRow[] = [
  {
    provider: "MOBIMEDICAL",
    mode: "FAKE",
    status: "HEALTHY",
    last_health_check_at: null,
    last_error: null,
  },
];

function setup(values: Record<string, string>, fail = false) {
  let calls = 0;
  const handler = createHealthHandler({
    env: { get: (name) => values[name] },
    loadIntegrations: () => {
      calls += 1;
      return fail ? Promise.reject(new Error("banco")) : Promise.resolve(rows);
    },
    now: () => new Date("2026-10-17T12:00:00Z"),
  });
  return { handler, calls: () => calls };
}

async function call(handler: (request: Request) => Promise<Response>, authorization?: string) {
  const headers: Record<string, string> = authorization ? { authorization } : {};
  const response = await handler(
    new Request("https://projeto.test/functions/v1/health", { headers }),
  );
  return { status: response.status, body: (await response.json()) as Record<string, unknown> };
}

Deno.test("sem segredo: resposta mínima e sem consultar o banco", async () => {
  const { handler, calls } = setup({ HEALTH_CHECK_SECRET: SECRET });
  const result = await call(handler);
  assertEquals(result.status, 200);
  assertEquals(result.body, { status: "ok", timestamp: "2026-10-17T12:00:00.000Z" });
  assertEquals(calls(), 0);
});

Deno.test("segredo errado: resposta mínima", async () => {
  const { handler, calls } = setup({ HEALTH_CHECK_SECRET: SECRET });
  const result = await call(handler, "Bearer outro");
  assertEquals(result.body.integrations, undefined);
  assertEquals(calls(), 0);
});

Deno.test("sem HEALTH_CHECK_SECRET configurado o detalhe nunca abre", async () => {
  const { handler, calls } = setup({});
  const result = await call(handler, "Bearer ");
  assertEquals(result.body.integrations, undefined);
  assertEquals(calls(), 0);
});

Deno.test("com segredo: detalhe das integrações", async () => {
  const { handler } = setup({ HEALTH_CHECK_SECRET: SECRET });
  const result = await call(handler, `Bearer ${SECRET}`);
  assertEquals(result.status, 200);
  assertEquals(result.body.status, "healthy");
  assertEquals(result.body.integrations, rows);
});

Deno.test("com segredo e banco fora: 503 sem detalhe", async () => {
  const { handler } = setup({ HEALTH_CHECK_SECRET: SECRET }, true);
  const result = await call(handler, `Bearer ${SECRET}`);
  assertEquals(result.status, 503);
  assertEquals(result.body.integrations, undefined);
});

Deno.test("com segredo: resumo do agendador quando disponível", async () => {
  const summary = { failureQueue: 2, scheduledJobsLate: 0, lastJobRunAt: null };
  const handler = createHealthHandler({
    env: { get: (name) => (name === "HEALTH_CHECK_SECRET" ? SECRET : undefined) },
    loadIntegrations: () => Promise.resolve(rows),
    loadScheduler: () => Promise.resolve(summary),
    now: () => new Date("2026-10-17T12:00:00Z"),
  });
  const open = await call(handler, `Bearer ${SECRET}`);
  assertEquals(open.status, 200);
  assertEquals(open.body.scheduler, summary);
  const closed = await call(handler);
  assertEquals(closed.body.scheduler, undefined);
});

Deno.test("com segredo e resumo do agendador fora: 503", async () => {
  const handler = createHealthHandler({
    env: { get: (name) => (name === "HEALTH_CHECK_SECRET" ? SECRET : undefined) },
    loadIntegrations: () => Promise.resolve(rows),
    loadScheduler: () => Promise.reject(new Error("banco")),
  });
  const result = await call(handler, `Bearer ${SECRET}`);
  assertEquals(result.status, 503);
  assertEquals(result.body.scheduler, undefined);
});
