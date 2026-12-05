// @vitest-environment node
import { spawn } from "node:child_process";
import { mkdtempSync, readFileSync } from "node:fs";
import { createServer, type IncomingHttpHeaders } from "node:http";
import type { AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { describe, expect, it } from "vitest";

const schedulerPath = resolve(process.cwd(), "scripts/eva-scheduler.mjs");
const RPC_PATH = "/rest/v1/rpc/eva_finance_postpaid_invoices_issue_daily";

type Received = { url: string; headers: IncomingHttpHeaders; body: string };

/** Runs the real scheduler for one tick against a local fake Supabase. */
async function firstTick(extraEnv: Record<string, string>, rpcReceipt: unknown) {
  const received: Received[] = [];
  const server = createServer((request, response) => {
    let body = "";
    request.on("data", (chunk) => (body += String(chunk)));
    request.on("end", () => {
      received.push({ url: request.url ?? "", headers: request.headers, body });
      response.writeHead(200, { "content-type": "application/json" });
      response.end(JSON.stringify(request.url === RPC_PATH ? rpcReceipt : {}));
    });
  });
  await new Promise<void>((done) => server.listen(0, "127.0.0.1", done));
  const { port } = server.address() as AddressInfo;
  const stateFile = join(mkdtempSync(join(tmpdir(), "eva-scheduler-postpaid-")), "state.json");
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
    const state = JSON.parse(readFileSync(stateFile, "utf8"));
    return { received, state };
  } finally {
    child.kill("SIGTERM");
    server.closeAllConnections();
    await new Promise((done) => server.close(done));
  }
}

const okReceipt = { ran: true, issued: 2, asOf: "2026-11-09", externalEffects: false };

describe("agendador: emissão diária das faturas pós-pagas", () => {
  it("fica desligado sem EVA_POSTPAID_INVOICE_ISSUE_ENABLED", async () => {
    const { received, state } = await firstTick({}, okReceipt);
    expect(received.some((item) => item.url === RPC_PATH)).toBe(false);
    expect(state.jobs["postpaid-invoice-issue"]).toMatchObject({
      enabled: false,
      lastStatus: "disabled",
    });
  }, 20_000);

  it("ligado, chama a RPC do banco com a chave de serviço e nada mais", async () => {
    const { received, state } = await firstTick(
      { EVA_POSTPAID_INVOICE_ISSUE_ENABLED: "true" },
      okReceipt,
    );
    const call = received.find((item) => item.url === RPC_PATH);
    expect(call).toBeDefined();
    expect(call?.headers.authorization).toBe("Bearer synthetic-service-role");
    expect(call?.headers.apikey).toBe("synthetic-service-role");
    expect(call?.headers["x-eva-scheduler-secret"]).toBeUndefined();
    expect(call?.headers["x-eva-internal-secret"]).toBeUndefined();
    expect(call?.body).toBe("{}");
    // Never routed to a Function.
    expect(received.some((item) => item.url.includes("/functions/v1/postpaid-invoice-issue"))).toBe(
      false,
    );
    expect(state.jobs["postpaid-invoice-issue"]).toMatchObject({
      enabled: true,
      lastStatus: "success",
    });
  }, 20_000);
});
