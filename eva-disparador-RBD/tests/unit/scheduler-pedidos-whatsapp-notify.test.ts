// @vitest-environment node
import { spawn } from "node:child_process";
import { mkdtempSync } from "node:fs";
import { createServer, type IncomingHttpHeaders } from "node:http";
import type { AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { describe, expect, it } from "vitest";

const schedulerPath = resolve(process.cwd(), "scripts/eva-scheduler.mjs");
const INTERNAL_SECRET = "fake-".padEnd(40, "0");

// Sobe o agendador real contra um Supabase falso e devolve as chamadas do worker de avisos.
async function run(extraEnv: Record<string, string>, internalSecret: string | undefined) {
  const calls: Array<{ url: string; headers: IncomingHttpHeaders }> = [];
  const server = createServer((request, response) => {
    request.resume();
    calls.push({ url: request.url ?? "", headers: request.headers });
    response.writeHead(200, { "content-type": "application/json" });
    response.end("{}");
  });
  await new Promise<void>((done) => server.listen(0, "127.0.0.1", done));
  const { port } = server.address() as AddressInfo;
  const stateFile = join(mkdtempSync(join(tmpdir(), "eva-scheduler-pwa-")), "state.json");
  const child = spawn(process.execPath, [schedulerPath, "run"], {
    env: {
      PATH: process.env.PATH ?? "",
      SUPABASE_URL: `http://127.0.0.1:${port}`,
      SUPABASE_SERVICE_ROLE_KEY: "synthetic-service-role",
      EVA_SCHEDULER_SHARED_SECRET: "synthetic-scheduler-secret",
      ...(internalSecret ? { EVA_INTERNAL_REQUEST_SECRET: internalSecret } : {}),
      EVA_SCHEDULER_INTERVAL_MS: "5000",
      EVA_SCHEDULER_STATE_FILE: stateFile,
      ...extraEnv,
    },
    stdio: "ignore",
  });
  try {
    await new Promise((done) => setTimeout(done, 2_500));
    return calls.filter((c) => c.url.endsWith("/functions/v1/pedidos-whatsapp-notify-worker"));
  } finally {
    child.kill("SIGTERM");
    server.closeAllConnections();
    await new Promise((done) => server.close(done));
  }
}

describe("agendador: avisos de pedido do MobiPedidos por WhatsApp", () => {
  it("ligado: chama a Edge com o segredo interno", async () => {
    const calls = await run({ EVA_SCHEDULER_PEDIDOS_WHATSAPP_ENABLED: "true" }, INTERNAL_SECRET);
    expect(calls.length).toBeGreaterThan(0);
    expect(calls[0].headers["x-eva-internal-secret"]).toBe(INTERNAL_SECRET);
  }, 20_000);

  it("desligado por padrão: não chama a Edge", async () => {
    expect(await run({}, INTERNAL_SECRET)).toHaveLength(0);
  }, 20_000);

  it("ligado sem segredo interno: ignora o job (falha fechada)", async () => {
    const calls = await run({ EVA_SCHEDULER_PEDIDOS_WHATSAPP_ENABLED: "true" }, undefined);
    expect(calls).toHaveLength(0);
  }, 20_000);
});
