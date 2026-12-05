// @vitest-environment node
import { spawn } from "node:child_process";
import { mkdtempSync, readFileSync } from "node:fs";
import { createServer } from "node:http";
import type { AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { describe, expect, it } from "vitest";
import { patientTrial } from "@/lib/patient-plan-client";

const migration = readFileSync(
  resolve(process.cwd(), "supabase/migrations/20261026210000_eva_clinic_degustacao.sql"),
  "utf8",
);

describe("degustação no portal", () => {
  const financial = (extra: Record<string, unknown>) =>
    ({
      role: "holder",
      contractId: null,
      financialStatus: "PAGANTE",
      coverageUntil: "2026-11-02T03:00:00Z",
      canConsultPaid: true,
      contracts: [],
      billingMode: "TRIAL",
      degustacaoId: "d1",
      trialKind: "CONSULTA",
      trialStatus: "ATIVA",
      trialLastDay: "2026-11-01",
      trialConsultationsLeft: 1,
      ...extra,
    }) as Parameters<typeof patientTrial>[0];

  it("lê a degustação ativa (consulta ou dias) e a encerrada", () => {
    expect(patientTrial(financial({}))).toEqual({
      status: "ATIVA",
      kind: "CONSULTA",
      lastDay: "2026-11-01",
      consultationsLeft: 1,
    });
    expect(patientTrial(financial({ trialKind: "DIAS", trialConsultationsLeft: null }))).toEqual({
      status: "ATIVA",
      kind: "DIAS",
      lastDay: "2026-11-01",
      consultationsLeft: null,
    });
    expect(
      patientTrial(
        financial({
          financialStatus: "CANCELADO",
          canConsultPaid: false,
          trialStatus: "ENCERRADA",
        }),
      ),
    ).toMatchObject({ status: "ENCERRADA" });
  });

  it("ignora contradições e outros modos de cobrança", () => {
    expect(patientTrial(financial({ billingMode: "COURTESY" }))).toBeNull();
    expect(patientTrial(financial({ financialStatus: "CANCELADO" }))).toBeNull();
    expect(patientTrial(financial({ trialStatus: "ENCERRADA" }))).toBeNull();
    expect(patientTrial(financial({ trialLastDay: "01/11" }))).toBeNull();
    expect(patientTrial(financial({ trialKind: "SEMANA" }))).toBeNull();
  });
});

describe("degustação no banco (migration 20261026210000)", () => {
  it("nasce desligada e nunca cria cobrança", () => {
    expect(migration).toMatch(/values\('eva\.clinic_trial',false\)/);
    expect(migration).not.toMatch(
      /insert into public\.eva_finance_(contracts|receivables|installments)/,
    );
    expect(migration).toContain("'billingMode','TRIAL'");
  });

  it("os textos do portal são os pedidos pelo dono", () => {
    expect(migration).toContain("'Degustação: '");
    expect(migration).toContain("' consulta grátis'");
    expect(migration).toContain("'Degustação até '");
  });

  it("expõe a função do contrato da coordenação com o retorno combinado", () => {
    expect(migration).toMatch(
      /create or replace function private\.eva_clinic_trial_active\(p_empresa uuid\)\s*returns table\(client_id uuid,trial_until timestamptz,kind text\)/,
    );
  });
});

const RPC_PATH = "/rest/v1/rpc/eva_clinic_degustacao_tick";

async function firstTick(extraEnv: Record<string, string>) {
  const received: Array<{ url: string; body: string }> = [];
  const server = createServer((request, response) => {
    let body = "";
    request.on("data", (chunk) => (body += String(chunk)));
    request.on("end", () => {
      received.push({ url: request.url ?? "", body });
      response.writeHead(200, { "content-type": "application/json" });
      response.end('{"ended":0}');
    });
  });
  await new Promise<void>((done) => server.listen(0, "127.0.0.1", done));
  const { port } = server.address() as AddressInfo;
  const stateFile = join(mkdtempSync(join(tmpdir(), "eva-scheduler-degustacao-")), "state.json");
  const child = spawn(
    process.execPath,
    [resolve(process.cwd(), "scripts/eva-scheduler.mjs"), "run"],
    {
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
    },
  );
  try {
    await new Promise((done) => setTimeout(done, 2_500));
    return received;
  } finally {
    child.kill("SIGTERM");
    server.closeAllConnections();
    await new Promise((done) => server.close(done));
  }
}

describe("agendador: degustação", () => {
  it("desligado por padrão: não chama a RPC", async () => {
    const received = await firstTick({});
    expect(received.some((call) => call.url === RPC_PATH)).toBe(false);
  }, 20_000);

  it("com EVA_CLINIC_DEGUSTACAO_WORKER_ENABLED=true chama a RPC com limite", async () => {
    const received = await firstTick({ EVA_CLINIC_DEGUSTACAO_WORKER_ENABLED: "true" });
    const call = received.find((item) => item.url === RPC_PATH);
    expect(call).toBeDefined();
    expect(JSON.parse(call?.body ?? "{}")).toEqual({ p_limit: 100 });
  }, 20_000);
});
