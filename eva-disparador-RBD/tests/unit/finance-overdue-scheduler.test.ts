// @vitest-environment node
import { spawn } from "node:child_process";
import { mkdtempSync } from "node:fs";
import { createServer, type IncomingHttpHeaders } from "node:http";
import type { AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { describe, expect, it } from "vitest";

const schedulerPath = resolve(process.cwd(), "scripts/eva-scheduler.mjs");
const RPC_PATH = "/rest/v1/rpc/eva_finance_mark_overdue_installments";

type Received = { url: string; headers: IncomingHttpHeaders; body: string };

/** Runs the real scheduler for one tick against a local fake Supabase. */
async function firstTick(extraEnv: Record<string, string>) {
  const received: Received[] = [];
  const server = createServer((request, response) => {
    let body = "";
    request.on("data", (chunk) => (body += String(chunk)));
    request.on("end", () => {
      received.push({ url: request.url ?? "", headers: request.headers, body });
      response.writeHead(200, { "content-type": "application/json" });
      response.end('{"marked":0}');
    });
  });
  await new Promise<void>((done) => server.listen(0, "127.0.0.1", done));
  const { port } = server.address() as AddressInfo;
  const stateFile = join(mkdtempSync(join(tmpdir(), "eva-scheduler-overdue-")), "state.json");
  const child = spawn(process.execPath, [schedulerPath, "run"], {
    env: {
      PATH: process.env.PATH ?? "",
      SUPABASE_URL: `http://127.0.0.1:${port}`,
      SUPABASE_SERVICE_ROLE_KEY: "synthetic-service-role",
      EVA_SCHEDULER_SHARED_SECRET: "synthetic-scheduler-secret",
      EVA_SCHEDULER_INTERVAL_MS: "5000",
      EVA_SCHEDULER_STATE_FILE: stateFile,
      ...extraEnv,
    },
    stdio: ["ignore", "ignore", "ignore"],
  });
  try {
    await new Promise((done) => setTimeout(done, 2_500));
    return received;
  } finally {
    child.kill("SIGTERM");
    server.closeAllConnections();
    await new Promise((done) => server.close(done));
  }
}

describe("agendador: parcelas vencidas (FIN-12)", () => {
  it("desligado por padrão: não chama a RPC", async () => {
    const received = await firstTick({});
    expect(received.some((call) => call.url === RPC_PATH)).toBe(false);
  }, 20_000);

  it("com EVA_FINANCE_OVERDUE_WORKER_ENABLED=true chama a RPC com service_role e limite", async () => {
    const received = await firstTick({ EVA_FINANCE_OVERDUE_WORKER_ENABLED: "true" });
    const call = received.find((item) => item.url === RPC_PATH);
    expect(call).toBeDefined();
    expect(call?.headers.authorization).toBe("Bearer synthetic-service-role");
    expect(call?.headers.apikey).toBe("synthetic-service-role");
    // A database RPC never receives the scheduler or internal secrets.
    expect(call?.headers["x-eva-scheduler-secret"]).toBeUndefined();
    expect(call?.headers["x-eva-internal-secret"]).toBeUndefined();
    expect(JSON.parse(call?.body ?? "{}")).toEqual({ p_limit: 500 });
  }, 20_000);
});
