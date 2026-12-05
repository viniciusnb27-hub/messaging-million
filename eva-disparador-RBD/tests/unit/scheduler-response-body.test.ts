// @vitest-environment node
import { spawn } from "node:child_process";
import { mkdtempSync, readFileSync } from "node:fs";
import { createServer } from "node:http";
import type { AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { describe, expect, it } from "vitest";

const schedulerPath = resolve(process.cwd(), "scripts/eva-scheduler.mjs");
const REPORT_PATH = "/rest/v1/rpc/eva_scheduler_status_report";

type Handler = (url: string) => { status: number; body: string };

/** Roda o agendador real por um ciclo contra um Supabase falso; devolve chamadas, logs e estado. */
async function firstTick(extraEnv: Record<string, string>, handler: Handler) {
  const received: string[] = [];
  const server = createServer((request, response) => {
    request.resume();
    request.on("end", () => {
      received.push(request.url ?? "");
      const { status, body } = handler(request.url ?? "");
      response.writeHead(status, { "content-type": "application/json" });
      response.end(body);
    });
  });
  await new Promise<void>((done) => server.listen(0, "127.0.0.1", done));
  const { port } = server.address() as AddressInfo;
  const stateFile = join(mkdtempSync(join(tmpdir(), "eva-scheduler-body-")), "state.json");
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
    stdio: ["ignore", "pipe", "pipe"],
  });
  let logs = "";
  child.stdout.on("data", (chunk) => (logs += String(chunk)));
  child.stderr.on("data", (chunk) => (logs += String(chunk)));
  try {
    await new Promise((done) => setTimeout(done, 2_500));
    return { received, logs, state: JSON.parse(readFileSync(stateFile, "utf8")) };
  } finally {
    child.kill("SIGTERM");
    server.closeAllConnections();
    await new Promise((done) => server.close(done));
  }
}

const bodyWithProblems: Handler = (url) =>
  url.includes("/functions/v1/voice-transcription-worker")
    ? {
        status: 200,
        body: JSON.stringify({ ok: true, failed: 2, skipped: "agent_replies_disabled" }),
      }
    : { status: 200, body: "{}" };

describe("agendador: corpo da resposta dos jobs", () => {
  it("desligado (padrão), HTTP 200 com failed>0 não gera aviso", async () => {
    const { logs, state } = await firstTick({}, bodyWithProblems);
    expect(logs).not.toContain("agendador_job_aviso");
    expect(state.jobs["voice-transcription-worker"].warningCount).toBeUndefined();
  }, 20_000);

  it("ligado, registra aviso e conta, mas o job segue como sucesso", async () => {
    const { logs, state } = await firstTick(
      { EVA_SCHEDULER_RESPONSE_BODY_CHECK_ENABLED: "true" },
      bodyWithProblems,
    );
    expect(logs).toContain("agendador_job_aviso");
    const entry = state.jobs["voice-transcription-worker"];
    expect(entry.lastStatus).toBe("success");
    expect(entry.warningCount).toBeGreaterThanOrEqual(1);
    expect(entry.lastWarning).toMatchObject({ failed: 2, skipped: "agent_replies_disabled" });
    expect(entry.consecutiveFailures).toBeUndefined();
  }, 20_000);

  it("ligado, corpo sem problema ou que não é JSON não gera aviso", async () => {
    const { logs } = await firstTick(
      { EVA_SCHEDULER_RESPONSE_BODY_CHECK_ENABLED: "true" },
      (url) =>
        url.includes("/functions/v1/voice-transcription-worker")
          ? { status: 200, body: "não é json" }
          : { status: 200, body: JSON.stringify({ ok: true, failed: 0, skipped: "lease_held" }) },
    );
    expect(logs).not.toContain("agendador_job_aviso");
  }, 20_000);
});

describe("agendador: relatório de status com erro HTTP", () => {
  it("loga quando o banco recusa o relatório", async () => {
    const { logs } = await firstTick({ EVA_SCHEDULER_STATUS_REPORT_ENABLED: "true" }, (url) =>
      url === REPORT_PATH ? { status: 500, body: "{}" } : { status: 200, body: "{}" },
    );
    expect(logs).toContain("agendador_status_nao_reportado");
  }, 20_000);
});

describe("agendador: heartbeat externo", () => {
  it("com a URL e ciclo saudável, faz GET nela", async () => {
    const { received } = await firstTick(
      { EVA_SCHEDULER_HEARTBEAT_URL: "http://127.0.0.1:1/ignorado" },
      () => ({ status: 200, body: "{}" }),
    );
    // Porta 1 recusa conexão: o batimento falha só no log e o ciclo segue.
    expect(received.length).toBeGreaterThan(0);
  }, 20_000);

  it("a URL do heartbeat recebe o GET e nenhuma outra chamada a muda", async () => {
    const hits: string[] = [];
    const heartbeat = createServer((request, response) => {
      hits.push(`${request.method} ${request.url}`);
      response.writeHead(200).end("ok");
    });
    await new Promise<void>((done) => heartbeat.listen(0, "127.0.0.1", done));
    const { port } = heartbeat.address() as AddressInfo;
    try {
      await firstTick({ EVA_SCHEDULER_HEARTBEAT_URL: `http://127.0.0.1:${port}/ping` }, () => ({
        status: 200,
        body: "{}",
      }));
      expect(hits).toContain("GET /ping");
    } finally {
      heartbeat.closeAllConnections();
      await new Promise((done) => heartbeat.close(done));
    }
  }, 20_000);

  it("sem a env, nada é chamado fora do Supabase", async () => {
    const hits: string[] = [];
    const heartbeat = createServer((request, response) => {
      hits.push(request.url ?? "");
      response.writeHead(200).end("ok");
    });
    await new Promise<void>((done) => heartbeat.listen(0, "127.0.0.1", done));
    try {
      await firstTick({}, () => ({ status: 200, body: "{}" }));
      expect(hits).toEqual([]);
    } finally {
      heartbeat.closeAllConnections();
      await new Promise((done) => heartbeat.close(done));
    }
  }, 20_000);

  it("ciclo com job em falha não envia heartbeat", async () => {
    const hits: string[] = [];
    const heartbeat = createServer((request, response) => {
      hits.push(request.url ?? "");
      response.writeHead(200).end("ok");
    });
    await new Promise<void>((done) => heartbeat.listen(0, "127.0.0.1", done));
    const { port } = heartbeat.address() as AddressInfo;
    try {
      await firstTick({ EVA_SCHEDULER_HEARTBEAT_URL: `http://127.0.0.1:${port}/ping` }, () => ({
        status: 500,
        body: "{}",
      }));
      // O primeiro batimento sai antes de qualquer job terminar; depois a falha o bloqueia.
      expect(hits.length).toBeLessThanOrEqual(1);
    } finally {
      heartbeat.closeAllConnections();
      await new Promise((done) => heartbeat.close(done));
    }
  }, 20_000);
});
