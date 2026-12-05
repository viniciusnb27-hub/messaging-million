import { spawn } from "node:child_process";
import { mkdtempSync, readFileSync } from "node:fs";
import { createServer } from "node:http";
import type { AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { describe, expect, it } from "vitest";

const schedulerPath = resolve(process.cwd(), "scripts/eva-scheduler.mjs");

async function runSchedulerFor(
  durationMs: number,
  extraEnv: Record<string, string>,
  respond: (job: string) => number,
) {
  const calls: Record<string, number> = {};
  const server = createServer((request, response) => {
    const job = request.url?.split("/").pop() ?? "";
    calls[job] = (calls[job] ?? 0) + 1;
    response.writeHead(respond(job), { "content-type": "application/json" });
    response.end("{}");
  });
  await new Promise<void>((done) => server.listen(0, "127.0.0.1", done));
  const { port } = server.address() as AddressInfo;
  const stateFile = join(mkdtempSync(join(tmpdir(), "eva-scheduler-")), "state.json");
  let output = "";
  const child = spawn(process.execPath, [schedulerPath, "run"], {
    env: {
      ...process.env,
      SUPABASE_URL: `http://127.0.0.1:${port}`,
      SUPABASE_SERVICE_ROLE_KEY: "service-role",
      EVA_SCHEDULER_SHARED_SECRET: "scheduler-secret",
      EVA_SCHEDULER_STATE_FILE: stateFile,
      ...extraEnv,
    },
    stdio: ["ignore", "pipe", "pipe"],
  });
  child.stdout.on("data", (chunk) => (output += chunk));
  child.stderr.on("data", (chunk) => (output += chunk));
  try {
    await new Promise((done) => setTimeout(done, durationMs));
    const state = JSON.parse(readFileSync(stateFile, "utf8"));
    return { calls, state, output };
  } finally {
    child.kill("SIGTERM");
    server.closeAllConnections();
    await new Promise((done) => server.close(done));
  }
}

describe("resiliência do agendador", () => {
  it("espera cada vez mais depois de falhas seguidas e não bombardeia a Edge", async () => {
    const { calls, state, output } = await runSchedulerFor(
      16_000,
      { AGENT_REPLIES_ENABLED: "true", EVA_SCHEDULER_INTERVAL_MS: "5000" },
      (job) => (job === "process-message-worker" ? 500 : 200),
    );
    // Ciclos em 0, 5, 10 e 15 s. Sem teto seriam 4 chamadas; com espera de 2x e 4x
    // o intervalo (10 s e 20 s) sobram 2: a primeira falha e uma nova tentativa.
    expect(calls["process-message-worker"]).toBeLessThanOrEqual(3);
    expect(state.jobs["process-message-worker"].lastStatus).toBe("failure");
    expect(state.jobs["process-message-worker"].consecutiveFailures).toBeGreaterThanOrEqual(2);
    expect(output).toContain("agendador_job_falhou");
    expect(output).toContain("O job respondeu com erro HTTP.");
  }, 30_000);

  it("registra o sucesso uma vez só, sem uma linha de log por chamada", async () => {
    const { calls, output } = await runSchedulerFor(
      11_000,
      { AGENT_REPLIES_ENABLED: "true", EVA_SCHEDULER_INTERVAL_MS: "5000" },
      () => 200,
    );
    expect(calls["process-message-worker"]).toBeGreaterThanOrEqual(2);
    const okLines = output
      .split("\n")
      .filter(
        (line) => line.includes("agendador_job_ok") && line.includes("process-message-worker"),
      );
    expect(okLines).toHaveLength(1);
  }, 30_000);

  it("usa o padrão quando o intervalo vem inválido, em vez de travar o laço", async () => {
    const { calls, output } = await runSchedulerFor(
      6_000,
      {
        AGENT_REPLIES_ENABLED: "true",
        EVA_SCHEDULER_INTERVAL_MS: "abc",
        EVA_VOICE_WORKER_INTERVAL_MS: "-1",
      },
      () => 200,
    );
    // Com NaN o laço dormia 1 ms e chamava a Edge milhares de vezes.
    expect(calls["process-message-worker"]).toBeLessThanOrEqual(3);
    expect(output).toContain("agendador_configuracao_invalida");
    expect(output).toContain("EVA_SCHEDULER_INTERVAL_MS");
  }, 30_000);

  it("consulta o worker de voz a cada 30 s por padrão", async () => {
    const { calls, state } = await runSchedulerFor(
      11_000,
      { EVA_SCHEDULER_INTERVAL_MS: "5000" },
      () => 200,
    );
    expect(calls["voice-transcription-worker"]).toBe(1);
    expect(state.jobs["voice-transcription-worker"].intervalMs).toBe(30_000);
  }, 30_000);
});
