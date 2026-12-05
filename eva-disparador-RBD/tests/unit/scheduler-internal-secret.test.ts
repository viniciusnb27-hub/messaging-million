// @vitest-environment node
import { spawn } from "node:child_process";
import { mkdtempSync, readFileSync } from "node:fs";
import { createServer, type IncomingHttpHeaders } from "node:http";
import type { AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { describe, expect, it } from "vitest";

const schedulerPath = resolve(process.cwd(), "scripts/eva-scheduler.mjs");
const INTERNAL_SECRET = "synthetic-internal-request-secret-0123456789";
const INTERNAL_JOBS = [
  "appointment-reminders-cron",
  "data-retention-worker",
  "email-delivery-worker",
  "followup-cron",
  "report-delivery-worker",
];

/** Runs the real scheduler for one tick against a local fake Supabase. */
async function firstTick(extraEnv: Record<string, string>) {
  const received: Record<string, IncomingHttpHeaders> = {};
  const server = createServer((request, response) => {
    received[request.url?.split("/").pop() ?? ""] = request.headers;
    response.writeHead(200, { "content-type": "application/json" });
    response.end("{}");
  });
  await new Promise<void>((done) => server.listen(0, "127.0.0.1", done));
  const { port } = server.address() as AddressInfo;
  const stateFile = join(mkdtempSync(join(tmpdir(), "eva-scheduler-secret-")), "state.json");
  let stderr = "";
  const child = spawn(process.execPath, [schedulerPath, "run"], {
    env: {
      PATH: process.env.PATH ?? "",
      SUPABASE_URL: `http://127.0.0.1:${port}`,
      SUPABASE_SERVICE_ROLE_KEY: "synthetic-service-role",
      EVA_SCHEDULER_SHARED_SECRET: "synthetic-scheduler-secret",
      EVA_SCHEDULER_INTERVAL_MS: "5000",
      EVA_SCHEDULER_STATE_FILE: stateFile,
      OUTBOUND_MESSAGES_ENABLED: "true",
      EMAIL_OUTBOUND_ENABLED: "true",
      EVA_DATA_RETENTION_ENABLED: "true",
      AGENT_REPLIES_ENABLED: "true",
      ...extraEnv,
    },
    stdio: ["ignore", "ignore", "pipe"],
  });
  child.stderr?.on("data", (chunk) => (stderr += String(chunk)));
  try {
    await new Promise((done) => setTimeout(done, 2_500));
    return { received, stderr };
  } finally {
    child.kill("SIGTERM");
    server.closeAllConnections();
    await new Promise((done) => server.close(done));
  }
}

describe("agendador: segredo interno para os workers que exigem requireInternalRequest", () => {
  it("manda x-eva-internal-secret só para e-mail, relatório, follow-up, lembrete e retenção", async () => {
    const { received } = await firstTick({ EVA_INTERNAL_REQUEST_SECRET: INTERNAL_SECRET });
    for (const job of INTERNAL_JOBS) {
      expect(received[job], job).toBeDefined();
      expect(received[job]["x-eva-internal-secret"]).toBe(INTERNAL_SECRET);
    }
    // Jobs authenticated by the scheduler secret never receive it.
    for (const job of ["process-message-worker", "voice-transcription-worker"]) {
      expect(received[job], job).toBeDefined();
      expect(received[job]["x-eva-internal-secret"]).toBeUndefined();
      expect(received[job]["x-eva-scheduler-secret"]).toBe("synthetic-scheduler-secret");
    }
  }, 20_000);

  it("sem o segredo, pula só esses jobs, avisa sem vazar nada e mantém os demais", async () => {
    const { received, stderr } = await firstTick({});
    for (const job of INTERNAL_JOBS) expect(received[job], job).toBeUndefined();
    expect(received["process-message-worker"]).toBeDefined();
    expect(received["voice-transcription-worker"]).toBeDefined();
    expect(stderr).toContain("agendador_jobs_ignorados_sem_segredo_interno");
    expect(stderr).not.toContain("synthetic-service-role");
  }, 20_000);

  it("o worker do Asaas continua recebendo o próprio segredo, não o interno", () => {
    const source = readFileSync(schedulerPath, "utf8");
    expect(source).toContain('"x-eva-internal-secret": config.asaasInboxWorkerSecret');
    expect(source).toContain('"x-eva-internal-secret": config.internalRequestSecret');
    expect(readFileSync("deploy/env/scheduler.env.example", "utf8")).toMatch(
      /EVA_SCHEDULER_SHARED_SECRET=[\s\S]*EVA_INTERNAL_REQUEST_SECRET=/,
    );
  });
});
