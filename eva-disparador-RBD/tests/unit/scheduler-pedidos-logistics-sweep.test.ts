// @vitest-environment node
import { spawn } from "node:child_process";
import { mkdtempSync } from "node:fs";
import { createServer, type IncomingHttpHeaders } from "node:http";
import type { AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { describe, expect, it } from "vitest";

const schedulerPath = resolve(process.cwd(), "scripts/eva-scheduler.mjs");
const SWEEP_SECRET = "synthetic-sweep-secret-0123456789";

// Sobe o agendador real contra um Supabase falso e devolve o que o sweep recebeu.
async function run(extraEnv: Record<string, string>) {
  const calls: Array<{ url: string; headers: IncomingHttpHeaders }> = [];
  const server = createServer((request, response) => {
    request.resume();
    calls.push({ url: request.url ?? "", headers: request.headers });
    response.writeHead(200, { "content-type": "application/json" });
    response.end("{}");
  });
  await new Promise<void>((done) => server.listen(0, "127.0.0.1", done));
  const { port } = server.address() as AddressInfo;
  const stateFile = join(mkdtempSync(join(tmpdir(), "eva-scheduler-sweep-")), "state.json");
  let output = "";
  const child = spawn(process.execPath, [schedulerPath, "run"], {
    env: {
      PATH: process.env.PATH ?? "",
      SUPABASE_URL: `http://127.0.0.1:${port}`,
      SUPABASE_SERVICE_ROLE_KEY: "synthetic-service-role",
      EVA_SCHEDULER_SHARED_SECRET: "synthetic-scheduler-secret",
      EVA_INTERNAL_REQUEST_SECRET: "fake-".padEnd(40, "0"),
      EVA_SCHEDULER_INTERVAL_MS: "5000",
      EVA_SCHEDULER_STATE_FILE: stateFile,
      ...extraEnv,
    },
    stdio: ["ignore", "pipe", "pipe"],
  });
  child.stdout?.on("data", (c) => (output += String(c)));
  child.stderr?.on("data", (c) => (output += String(c)));
  try {
    await new Promise((done) => setTimeout(done, 2_500));
    return {
      sweep: calls.filter((c) => c.url.endsWith("/functions/v1/pedidos-logistics/sweep")),
      output,
    };
  } finally {
    child.kill("SIGTERM");
    server.closeAllConnections();
    await new Promise((done) => server.close(done));
  }
}

describe("agendador: sweep do MobiPedidos (pedidos-logistics)", () => {
  it("ligado com segredo: chama a Edge com x-sweep-secret e sem o segredo interno", async () => {
    const { sweep } = await run({
      EVA_PEDIDOS_LOGISTICS_SWEEP_ENABLED: "true",
      PEDIDOS_LOGISTICS_SWEEP_SECRET: SWEEP_SECRET,
    });
    expect(sweep.length).toBeGreaterThan(0);
    expect(sweep[0].headers["x-sweep-secret"]).toBe(SWEEP_SECRET);
    expect(sweep[0].headers["x-eva-internal-secret"]).toBeUndefined();
  }, 20_000);

  it("desligado por padrão: nem chama a Edge, mesmo com o segredo presente", async () => {
    const { sweep } = await run({ PEDIDOS_LOGISTICS_SWEEP_SECRET: SWEEP_SECRET });
    expect(sweep).toHaveLength(0);
  }, 20_000);

  it("ligado sem segredo: recusa subir, diz o que falta e não vaza valor", async () => {
    const { sweep, output } = await run({ EVA_PEDIDOS_LOGISTICS_SWEEP_ENABLED: "true" });
    expect(sweep).toHaveLength(0);
    expect(output).toContain("PEDIDOS_LOGISTICS_SWEEP_SECRET");
    expect(output).not.toContain("synthetic-scheduler-secret");
    expect(output).not.toContain("synthetic-service-role");
  }, 20_000);
});
