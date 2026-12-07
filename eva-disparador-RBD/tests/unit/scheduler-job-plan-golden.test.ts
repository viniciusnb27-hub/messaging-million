// @vitest-environment node
import { spawn } from "node:child_process";
import { mkdtempSync, readFileSync } from "node:fs";
import { createServer } from "node:http";
import type { AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { describe, expect, it } from "vitest";

// Retrato do comportamento do agendador no primeiro ciclo: quais jobs ele chama,
// com quais cabeçalhos e corpo, e o estado (ligado, intervalo) que grava para o
// healthcheck. Serve de prova de que a simplificação do eva-scheduler.mjs não
// muda nada: o mesmo retrato antes e depois.
const schedulerPath = resolve(process.cwd(), "scripts/eva-scheduler.mjs");

const ALL_FLAGS = {
  OUTBOUND_MESSAGES_ENABLED: "true",
  WHATSAPP_CAMPAIGNS_ENABLED: "true",
  AGENT_REPLIES_ENABLED: "true",
  EMAIL_OUTBOUND_ENABLED: "true",
  EVA_DATA_RETENTION_ENABLED: "true",
  EVA_FOLLOWUP_ENGINE_ENABLED: "true",
  SALVY_INVENTORY_SYNC_ENABLED: "true",
  SALVY_AUTOMATIC_RECONNECT_ENABLED: "true",
  AUTOMIND_WARMUP_ENABLED: "true",
  EVA_ASAAS_INBOX_WORKER_ENABLED: "true",
  EVA_ASAAS_INBOX_WORKER_SECRET: "synthetic-asaas-inbox-secret",
  EVA_EVENT_INBOX_WORKER_ENABLED: "true",
  EVA_NFSE_WORKER_ENABLED: "true",
  EVA_SYSTEM_HEALTH_ALERT_ENABLED: "true",
  EVA_PATIENT_FIRST_ACCESS_OTP_WORKER_ENABLED: "true",
  EVA_CLINIC_LSX_IMPORT_WORKER_ENABLED: "true",
  EVA_CLINIC_LSX_PROFILE_MIRROR_WORKER_ENABLED: "true",
  EVA_CLINIC_LSX_CADASTRO_PULL_WORKER_ENABLED: "true",
  EVA_FINANCE_OVERDUE_WORKER_ENABLED: "true",
  EVA_META_ADS_SYNC_ENABLED: "true",
  EVA_INFRA_BILLING_SYNC_ENABLED: "true",
  EVA_PEDIDOS_GOOGLE_BUSINESS_SYNC_ENABLED: "true",
  EVA_CLINIC_DEGUSTACAO_WORKER_ENABLED: "true",
  EVA_ADS_CONVERSIONS_WORKER_ENABLED: "true",
  EVA_OPS_TELEMETRY_RETENTION_WORKER_ENABLED: "true",
  EVA_CONVERSATION_OUTCOMES_WORKER_ENABLED: "true",
  EVA_CONVERSATION_INSIGHTS_WORKER_ENABLED: "true",
  EVA_POSTCONSULT_ENGINE_ENABLED: "true",
  EVA_FLOW_ENGINE_ENABLED: "true",
  EVA_FINANCE_DAILY_RECONCILIATION_WORKER_ENABLED: "true",
  EVA_SUPERVISOR_WORKER_ENABLED: "true",
  EVA_PORTAL_HANDOFF_ABANDONO_WORKER_ENABLED: "true",
  EVA_PATIENT_ERASURE_WORKER_ENABLED: "true",
  EVA_SUPERVISOR_RESUMO_WORKER_ENABLED: "true",
  EVA_BILLING_NONPAYMENT_WORKER_ENABLED: "true",
  EVA_WHATSAPP_AVISOS_WORKER_ENABLED: "true",
  EVA_FRANQUIA_REDISTRIBUIR_WORKER_ENABLED: "true",
  EVA_POSTPAID_INVOICE_ISSUE_ENABLED: "true",
  EVA_FUNNEL_DEADLINES_WORKER_ENABLED: "true",
  EVA_LEAD_PROFILE_WORKER_ENABLED: "true",
  EVA_PATIENT_CARD_REFUSAL_WORKER_ENABLED: "true",
  EVA_FINANCE_MONTH_CLOSE_AUTO_WORKER_ENABLED: "true",
  EVA_FINANCE_PAYABLES_ALERTS_WORKER_ENABLED: "true",
  EVA_AGENT_JOB_EXHAUSTED_ENABLED: "true",
  EVA_CONVERSATION_AUTO_RETURN_ENABLED: "true",
  EVA_CHANNEL_HEALTH_NOTIFY_ENABLED: "true",
  EVA_AI_COST_CAP_ENABLED: "true",
  EVA_REPLY_SCOPE_EXPIRY_ENABLED: "true",
};

const ALL_INTERVALS_BELOW_MINIMUM = {
  EVA_SCHEDULER_INTERVAL_MS: "1",
  EVA_DATA_RETENTION_INTERVAL_MS: "1",
  AUTOMIND_WARMUP_SWEEP_INTERVAL_MS: "1",
  EVA_SYSTEM_HEALTH_ALERT_INTERVAL_MS: "1",
  EVA_CLINIC_LSX_IMPORT_WORKER_INTERVAL_MS: "1",
  EVA_CLINIC_LSX_PROFILE_MIRROR_WORKER_INTERVAL_MS: "1",
  EVA_CLINIC_LSX_CADASTRO_PULL_WORKER_INTERVAL_MS: "1",
  EVA_FINANCE_OVERDUE_WORKER_INTERVAL_MS: "1",
  EVA_META_ADS_SYNC_INTERVAL_MS: "1",
  EVA_INFRA_BILLING_SYNC_INTERVAL_MS: "1",
  EVA_PEDIDOS_GOOGLE_BUSINESS_SYNC_INTERVAL_MS: "1",
  EVA_CLINIC_DEGUSTACAO_WORKER_INTERVAL_MS: "1",
  EVA_ADS_CONVERSIONS_WORKER_INTERVAL_MS: "1",
  EVA_EMAIL_INTERVAL_MS: "1",
  EVA_BLAST_INTERVAL_MS: "1",
  EVA_FOLLOWUP_INTERVAL_MS: "1",
  EVA_REMINDER_INTERVAL_MS: "1",
  SALVY_INVENTORY_INTERVAL_MS: "1",
  EVA_ASAAS_INBOX_WORKER_INTERVAL_MS: "1",
  EVA_PATIENT_FIRST_ACCESS_OTP_WORKER_INTERVAL_MS: "1",
  EVA_OPS_TELEMETRY_RETENTION_WORKER_INTERVAL_MS: "1",
  EVA_CONVERSATION_OUTCOMES_WORKER_INTERVAL_MS: "1",
  EVA_CONVERSATION_INSIGHTS_WORKER_INTERVAL_MS: "1",
  EVA_POSTCONSULT_ENGINE_INTERVAL_MS: "1",
  EVA_FLOW_ENGINE_INTERVAL_MS: "1",
  EVA_FINANCE_DAILY_RECONCILIATION_WORKER_INTERVAL_MS: "1",
  EVA_SUPERVISOR_WORKER_INTERVAL_MS: "1",
  EVA_PORTAL_HANDOFF_ABANDONO_WORKER_INTERVAL_MS: "1",
  EVA_PATIENT_ERASURE_WORKER_INTERVAL_MS: "1",
  EVA_SUPERVISOR_RESUMO_WORKER_INTERVAL_MS: "1",
  EVA_BILLING_NONPAYMENT_WORKER_INTERVAL_MS: "1",
  EVA_WHATSAPP_AVISOS_WORKER_INTERVAL_MS: "1",
  EVA_FRANQUIA_REDISTRIBUIR_WORKER_INTERVAL_MS: "1",
  EVA_POSTPAID_INVOICE_ISSUE_INTERVAL_MS: "1",
  EVA_FUNNEL_DEADLINES_WORKER_INTERVAL_MS: "1",
  EVA_LEAD_PROFILE_WORKER_INTERVAL_MS: "1",
  EVA_PATIENT_CARD_REFUSAL_WORKER_INTERVAL_MS: "1",
  EVA_FINANCE_MONTH_CLOSE_AUTO_WORKER_INTERVAL_MS: "1",
  EVA_FINANCE_PAYABLES_ALERTS_WORKER_INTERVAL_MS: "1",
};

const ALL_INTERVALS_EXPLICIT = Object.fromEntries(
  Object.keys(ALL_INTERVALS_BELOW_MINIMUM).map((name, index) => [
    name,
    String(48 * 60 * 60_000 + index * 1_000),
  ]),
);

type Call = {
  path: string;
  body: string;
  outbound?: string;
  agentReplies?: string;
  emailOutbound?: string;
  internalSecret?: string;
  schedulerSecret: boolean;
};

/** Roda o agendador real por um ciclo contra um Supabase falso local. */
async function firstTick(extraEnv: Record<string, string>) {
  const calls: Call[] = [];
  const server = createServer((request, response) => {
    let body = "";
    request.on("data", (chunk) => (body += String(chunk)));
    request.on("end", () => {
      const header = (name: string) => {
        const value = request.headers[name];
        return Array.isArray(value) ? value.join(",") : value;
      };
      calls.push({
        path: (request.url ?? "").replace(/^\/(functions\/v1|rest\/v1)\//, "$1:"),
        body,
        outbound: header("x-eva-outbound-enabled"),
        agentReplies: header("x-eva-agent-replies-enabled"),
        emailOutbound: header("x-eva-email-outbound-enabled"),
        internalSecret: header("x-eva-internal-secret"),
        schedulerSecret: header("x-eva-scheduler-secret") === "synthetic-scheduler-secret",
      });
      response.writeHead(200, { "content-type": "application/json" });
      response.end("{}");
    });
  });
  await new Promise<void>((done) => server.listen(0, "127.0.0.1", done));
  const { port } = server.address() as AddressInfo;
  const stateFile = join(mkdtempSync(join(tmpdir(), "eva-scheduler-golden-")), "state.json");
  let stderr = "";
  const child = spawn(process.execPath, [schedulerPath, "run"], {
    env: {
      PATH: process.env.PATH ?? "",
      SUPABASE_URL: `http://127.0.0.1:${port}`,
      SUPABASE_SERVICE_ROLE_KEY: "synthetic-service-role",
      EVA_SCHEDULER_SHARED_SECRET: "synthetic-scheduler-secret",
      EVA_SCHEDULER_STATE_FILE: stateFile,
      ...extraEnv,
    },
    stdio: ["ignore", "ignore", "pipe"],
  });
  child.stderr?.on("data", (chunk) => (stderr += String(chunk)));
  try {
    // Espera o primeiro ciclo terminar: a transcrição de voz (sempre ligada) foi
    // gravada no estado e nenhuma chamada nova chegou por 800 ms. Os jobs do
    // ciclo seguinte só voltam depois de 5 s (intervalo mínimo).
    const startedAt = Date.now();
    let seen = -1;
    let stableSince = Date.now();
    while (Date.now() - startedAt < 4_500) {
      await new Promise((done) => setTimeout(done, 100));
      if (calls.length !== seen) {
        seen = calls.length;
        stableSince = Date.now();
        continue;
      }
      let voiceDone = false;
      try {
        const current = JSON.parse(readFileSync(stateFile, "utf8"));
        voiceDone = Boolean(current.jobs?.["voice-transcription-worker"]?.lastAttemptAt);
      } catch {
        // o arquivo ainda não existe ou está sendo trocado
      }
      if (voiceDone && Date.now() - stableSince >= 800) break;
    }
    const state = JSON.parse(readFileSync(stateFile, "utf8"));
    const jobs = Object.fromEntries(
      Object.entries(state.jobs as Record<string, { enabled: boolean; intervalMs: number }>).map(
        ([name, entry]) => [name, `${entry.enabled ? "on" : "off"} ${entry.intervalMs}`],
      ),
    );
    return {
      calls: calls.sort((a, b) => a.path.localeCompare(b.path)),
      state: {
        intervalMs: state.intervalMs,
        retentionEnabled: state.retentionEnabled,
        retentionIntervalMs: state.retentionIntervalMs,
        jobOrder: Object.keys(state.jobs).join(","),
        jobs,
      },
      warnings: stderr
        .split("\n")
        .filter((line) => line.includes("agendador_jobs_ignorados_sem_segredo_interno")),
    };
  } finally {
    child.kill("SIGTERM");
    server.closeAllConnections();
    await new Promise((done) => server.close(done));
  }
}

describe("agendador: retrato do primeiro ciclo (prova da simplificação)", () => {
  it("sem nenhuma flag só roda a transcrição de voz", async () => {
    expect(await firstTick({})).toMatchSnapshot();
  }, 15_000);

  it("com todas as flags e o segredo interno, nos intervalos padrão", async () => {
    expect(
      await firstTick({ ...ALL_FLAGS, EVA_INTERNAL_REQUEST_SECRET: "synthetic-internal" }),
    ).toMatchSnapshot();
  }, 15_000);

  it("sem o segredo interno pula só os jobs que exigem o segredo", async () => {
    expect(await firstTick(ALL_FLAGS)).toMatchSnapshot();
  }, 15_000);

  it("só campanhas ligadas: o blast recebe outbound=true e o resto não", async () => {
    expect(await firstTick({ WHATSAPP_CAMPAIGNS_ENABLED: "true" })).toMatchSnapshot();
  }, 15_000);

  it("confere recibos com campanhas e envios desligados, sem habilitar a fila", async () => {
    const result = await firstTick({ WHATSAPP_OFFICIAL_RECONCILIATION_ENABLED: "true" });
    const blastCalls = result.calls.filter((call) => call.path === "functions/v1:blast-processor");
    expect(blastCalls).toHaveLength(1);
    expect(JSON.parse(blastCalls[0].body)).toEqual({ reconcile_only: true });
    expect(blastCalls[0].outbound).toBe("false");
    expect(result.state.jobs["blast-processor"]).toMatch(/^on /);
    expect(
      result.calls.some((call) => call.path === "functions/v1:eva-campanhas-lotes-advance"),
    ).toBe(false);
  }, 15_000);

  it("intervalos abaixo do mínimo sobem para o mínimo", async () => {
    expect(
      await firstTick({
        ...ALL_FLAGS,
        ...ALL_INTERVALS_BELOW_MINIMUM,
        EVA_INTERNAL_REQUEST_SECRET: "synthetic-internal",
      }),
    ).toMatchSnapshot();
  }, 15_000);

  it("intervalos explícitos acima do mínimo são respeitados", async () => {
    expect(
      await firstTick({
        ...ALL_FLAGS,
        ...ALL_INTERVALS_EXPLICIT,
        EVA_SCHEDULER_INTERVAL_MS: "5000",
        EVA_INTERNAL_REQUEST_SECRET: "synthetic-internal",
      }),
    ).toMatchSnapshot();
  }, 15_000);
});
