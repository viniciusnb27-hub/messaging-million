// @vitest-environment node
import { spawn } from "node:child_process";
import { mkdtempSync, readFileSync } from "node:fs";
import { createServer } from "node:http";
import type { AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { describe, expect, it } from "vitest";

// Trem 47: o deploy/env/scheduler.env.example traz os workers do MVP preparados e DESLIGADOS.
// Prova: carregando esse arquivo como está, o agendador não chama nenhum job desses workers
// (degustação, não pagamento, Flow, caixa de eventos, atraso, alertas).
const root = process.cwd();
const schedulerPath = resolve(root, "scripts/eva-scheduler.mjs");
const GATES = [
  "EVA_CLINIC_DEGUSTACAO_WORKER_ENABLED",
  "EVA_BILLING_NONPAYMENT_WORKER_ENABLED",
  "EVA_FLOW_ENGINE_ENABLED",
  "EVA_FOLLOWUP_ENGINE_ENABLED",
  "EVA_EVENT_INBOX_WORKER_ENABLED",
  "EVA_ASAAS_INBOX_WORKER_ENABLED",
  "EVA_FINANCE_OVERDUE_WORKER_ENABLED",
  "EVA_SYSTEM_HEALTH_ALERT_ENABLED",
  "EVA_WHATSAPP_AVISOS_WORKER_ENABLED",
  "EVA_FRANQUIA_REDISTRIBUIR_WORKER_ENABLED",
  "EVA_POSTPAID_INVOICE_ISSUE_ENABLED",
  "EVA_FUNNEL_DEADLINES_WORKER_ENABLED",
  "EVA_LEAD_PROFILE_WORKER_ENABLED",
  "EVA_PATIENT_CARD_REFUSAL_WORKER_ENABLED",
  "EVA_FINANCE_MONTH_CLOSE_AUTO_WORKER_ENABLED",
  "EVA_FINANCE_PAYABLES_ALERTS_WORKER_ENABLED",
  "EVA_CLINIC_LSX_CADASTRO_PULL_WORKER_ENABLED",
  "EVA_PEDIDOS_LOGISTICS_SWEEP_ENABLED",
  "EVA_SCHEDULER_PEDIDOS_WHATSAPP_ENABLED",
];

function parseEnv(text: string) {
  const env: Record<string, string> = {};
  for (const line of text.split(/\r?\n/)) {
    const match = /^([A-Z0-9_]+)=(.*)$/.exec(line);
    if (match) env[match[1]] = match[2];
  }
  return env;
}

describe("scheduler.env.example: workers do MVP nascem desligados", () => {
  const example = parseEnv(readFileSync(resolve(root, "deploy/env/scheduler.env.example"), "utf8"));

  it("lista cada gate como false", () => {
    for (const gate of GATES) expect(example[gate], gate).toBe("false");
  });

  it("com o arquivo de exemplo carregado, o agendador só chama a transcrição de voz", async () => {
    const paths: string[] = [];
    const server = createServer((request, response) => {
      request.resume();
      request.on("end", () => {
        paths.push(request.url ?? "");
        response.writeHead(200, { "content-type": "application/json" });
        response.end("{}");
      });
    });
    await new Promise<void>((done) => server.listen(0, "127.0.0.1", done));
    const { port } = server.address() as AddressInfo;
    const stateFile = join(mkdtempSync(join(tmpdir(), "eva-scheduler-off-")), "state.json");
    const child = spawn(process.execPath, [schedulerPath, "run"], {
      env: {
        PATH: process.env.PATH ?? "",
        ...example,
        SUPABASE_URL: `http://127.0.0.1:${port}`,
        SUPABASE_SERVICE_ROLE_KEY: "synthetic-service-role",
        EVA_SCHEDULER_SHARED_SECRET: "synthetic-scheduler-secret",
        EVA_INTERNAL_REQUEST_SECRET: "fake-".padEnd(40, "0"),
        EVA_SCHEDULER_STATE_FILE: stateFile,
      },
      stdio: "ignore",
    });
    try {
      const startedAt = Date.now();
      let voiceDone = false;
      while (Date.now() - startedAt < 4_500 && !voiceDone) {
        await new Promise((done) => setTimeout(done, 150));
        try {
          const state = JSON.parse(readFileSync(stateFile, "utf8"));
          voiceDone = Boolean(state.jobs?.["voice-transcription-worker"]?.lastAttemptAt);
          if (voiceDone) {
            for (const [name, job] of Object.entries(
              state.jobs as Record<string, { enabled: boolean }>,
            )) {
              if (name !== "voice-transcription-worker") expect(job.enabled, name).toBe(false);
            }
          }
        } catch {
          // o arquivo ainda não existe ou está sendo trocado
        }
      }
      expect(voiceDone).toBe(true);
      await new Promise((done) => setTimeout(done, 600));
      expect(paths.filter((path) => !path.includes("voice-transcription"))).toEqual([]);
    } finally {
      child.kill("SIGTERM");
      server.closeAllConnections();
      await new Promise((done) => server.close(done));
    }
  }, 15_000);
});
