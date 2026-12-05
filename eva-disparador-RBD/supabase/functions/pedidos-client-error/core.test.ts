import { createMemoryRateLimiter } from "../pedidos-order-core/core.ts";
import { createClientErrorHandler } from "./core.ts";

function assertEquals<T>(actual: T, expected: T): void {
  if (JSON.stringify(actual) !== JSON.stringify(expected)) {
    throw new Error(`expected ${JSON.stringify(expected)}, got ${JSON.stringify(actual)}`);
  }
}

const URL_ = "https://edge.test/functions/v1/pedidos-client-error";
const post = (body: unknown, headers: Record<string, string> = { Origin: "https://app.test" }) =>
  new Request(URL_, {
    method: "POST",
    body: typeof body === "string" ? body : JSON.stringify(body),
    headers,
  });
const valid = {
  message: "boom",
  stack: "at x",
  route: "/ops/orders",
  source: "window",
  release: "abc",
};

function make(
  opts: {
    enabled?: boolean;
    data?: unknown;
    error?: { code?: string } | null;
    limit?: number;
  } = {},
) {
  const calls: Array<{ fn: string; args: Record<string, unknown> }> = [];
  const events: Array<Record<string, unknown>> = [];
  const handler = createClientErrorHandler({
    enabled: opts.enabled ?? true,
    client: () => ({
      rpc: (fn, args) => {
        calls.push({ fn, args });
        return Promise.resolve({ data: opts.data ?? { logged: true }, error: opts.error ?? null });
      },
    }),
    allowedOrigins: ["https://app.test"],
    limiter: createMemoryRateLimiter(opts.limit ?? 100, 60_000),
    log: (event) => events.push(event),
  });
  return { handler, calls, events };
}

Deno.test("fica desligado sem a flag e nunca grava", async () => {
  const { handler, calls } = make({ enabled: false });
  assertEquals((await handler(post(valid))).status, 503);
  assertEquals(calls.length, 0);
});

Deno.test("grava só pela RPC e registra o evento para alerta", async () => {
  const { handler, calls, events } = make();
  const response = await handler(post(valid, { Origin: "https://app.test" }));
  assertEquals(response.status, 202);
  assertEquals(response.headers.get("Access-Control-Allow-Origin"), "https://app.test");
  assertEquals(calls[0].fn, "mobipedidos_log_client_error");
  assertEquals(calls[0].args.p_source, "window");
  assertEquals(events[0].event, "client_error");
});

Deno.test("repetição deduplicada não gera evento novo", async () => {
  const { handler, events } = make({ data: { logged: false, deduplicated: true } });
  assertEquals((await handler(post(valid))).status, 202);
  assertEquals(events.length, 0);
});

Deno.test("recusa campo extra, origem inválida, corpo grande e JSON ruim", async () => {
  const { handler, calls } = make();
  assertEquals((await handler(post({ ...valid, order: { total: 1 } }))).status, 400);
  assertEquals((await handler(post({ ...valid, source: "outro" }))).status, 400);
  assertEquals((await handler(post({ ...valid, message: "" }))).status, 400);
  assertEquals((await handler(post("x".repeat(9000)))).status, 400);
  assertEquals((await handler(post("{nao-json"))).status, 400);
  assertEquals(calls.length, 0);
});

Deno.test("só POST, sem curinga de origem, e aplica rate limit", async () => {
  const { handler } = make({ limit: 1 });
  assertEquals((await handler(new Request(URL_, { method: "GET" }))).status, 405);
  const stranger = await handler(post(valid, { Origin: "https://evil.test" }));
  assertEquals(stranger.status, 403);
  assertEquals(stranger.headers.get("Access-Control-Allow-Origin"), null);
  assertEquals((await handler(post(valid, {}))).status, 403);
  assertEquals((await handler(post(valid))).status, 202);
  assertEquals((await handler(post(valid))).status, 429);
});

Deno.test("erro do banco vira 500 sem vazar detalhe", async () => {
  const { handler, events } = make({ error: { code: "42P01" } });
  const response = await handler(post(valid));
  assertEquals(response.status, 500);
  assertEquals((await response.json()).code, "MP-CLIENT-500-INTERNAL");
  assertEquals(events[0].event, "client_error_store_failed");
});
