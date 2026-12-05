// @vitest-environment node
import { spawn } from "node:child_process";
import { mkdtempSync } from "node:fs";
import { createServer } from "node:http";
import type { AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { describe, expect, it } from "vitest";

const schedulerPath = resolve(process.cwd(), "scripts/eva-scheduler.mjs");
const REPORT_PATH = "/rest/v1/rpc/eva_scheduler_status_report";

/** Roda o agendador real por um ciclo contra um Supabase falso e devolve o que ele chamou. */
async function firstTick(extraEnv: Record<string, string>) {
  const received: { url: string; authorization?: string; body: string }[] = [];
  const server = createServer((request, response) => {
    let body = "";
    request.on("data", (chunk) => (body += String(chunk)));
    request.on("end", () => {
      received.push({
        url: request.url ?? "",
        authorization: request.headers.authorization,
        body,
      });
      response.writeHead(200, { "content-type": "application/json" });
      response.end("{}");
    });
  });
  await new Promise<void>((done) => server.listen(0, "127.0.0.1", done));
  const { port } = server.address() as AddressInfo;
  const stateFile = join(mkdtempSync(join(tmpdir(), "eva-scheduler-status-")), "state.json");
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

describe("agendador: estado dos robôs para o painel de saúde", () => {
  it("sem EVA_SCHEDULER_STATUS_REPORT_ENABLED não chama o banco", async () => {
    const received = await firstTick({});
    expect(received.some((item) => item.url === REPORT_PATH)).toBe(false);
  }, 20_000);

  it("ligado, publica a lista de robôs com a chave de serviço", async () => {
    const received = await firstTick({ EVA_SCHEDULER_STATUS_REPORT_ENABLED: "true" });
    const call = received.find((item) => item.url === REPORT_PATH);
    expect(call).toBeDefined();
    expect(call?.authorization).toBe("Bearer synthetic-service-role");
    const jobs = (JSON.parse(call?.body ?? "{}") as { p_jobs: { job: string; enabled: boolean }[] })
      .p_jobs;
    expect(jobs.length).toBeGreaterThan(5);
    expect(
      jobs.every((job) => typeof job.job === "string" && typeof job.enabled === "boolean"),
    ).toBe(true);
  }, 20_000);
});
