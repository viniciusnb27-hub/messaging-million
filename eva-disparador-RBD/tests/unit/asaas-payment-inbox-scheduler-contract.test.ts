import { describe, expect, it } from "vitest";
import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { spawnSync } from "node:child_process";

const scopedAuthorization = JSON.stringify({
  enabled: true,
  empresaId: "8669ed16-61bf-41e1-a95a-35d27ea2972e",
  productId: "60b8234a-cc43-4976-81ed-2919b3fde541",
  accountRef: "acct_mobimedical_prod",
});

function runSchedulerConfigcheck(overrides: Record<string, string | undefined> = {}) {
  const env: Record<string, string> = {
    PATH: process.env.PATH ?? "",
    SUPABASE_URL: "https://supabase.example.invalid",
    SUPABASE_SERVICE_ROLE_KEY: "synthetic-test-service-role",
    EVA_SCHEDULER_SHARED_SECRET: "synthetic-test-scheduler-secret",
  };
  for (const [key, value] of Object.entries(overrides)) {
    if (value === undefined) delete env[key];
    else env[key] = value;
  }
  return spawnSync(process.execPath, ["scripts/eva-scheduler.mjs", "configcheck"], {
    cwd: process.cwd(),
    env,
    encoding: "utf8",
  });
}

describe("Asaas inbox scheduler registration", () => {
  it("is disabled by default and only injects the worker's own internal secret", async () => {
    const scheduler = await readFile(resolve(process.cwd(), "scripts/eva-scheduler.mjs"), "utf8");
    expect(scheduler).toContain('env.EVA_ASAAS_INBOX_WORKER_ENABLED === "true"');
    expect(scheduler).toContain('"asaas-payment-inbox-worker"');
    expect(scheduler).toContain('"x-eva-internal-secret": config.asaasInboxWorkerSecret');
    expect(scheduler).toContain(
      "EVA_ASAAS_INBOX_WORKER_SECRET (obrigatório com EVA_ASAAS_INBOX_WORKER_ENABLED=true)",
    );
    expect(scheduler).toContain("EVA_ASAAS_INBOX_WORKER_SCOPED_AUTHORIZATION");
  });

  it("documents the scheduler-only invocation contract in the inventory", async () => {
    const inventory = await readFile(
      resolve(process.cwd(), "supabase/functions/inventory.extensions.json"),
      "utf8",
    );
    expect(inventory).toContain('"asaas-payment-inbox-worker"');
    expect(inventory).toContain("EVA_ASAAS_INBOX_WORKER_ENABLED=true");
    expect(inventory).toContain("EVA_ASAAS_INBOX_WORKER_SECRET");
  });

  it("preserves the explicitly unscoped legacy scheduler configuration", () => {
    const result = runSchedulerConfigcheck({
      EVA_ASAAS_INBOX_WORKER_ENABLED: "true",
      EVA_ASAAS_INBOX_WORKER_SECRET: "synthetic-test-worker-secret",
    });
    expect(result.status).toBe(0);
  });

  it("accepts a valid exact-scope configuration without exposing its account in output", () => {
    const result = runSchedulerConfigcheck({
      EVA_ASAAS_INBOX_WORKER_ENABLED: "true",
      EVA_ASAAS_INBOX_WORKER_SECRET: "synthetic-test-worker-secret",
      EVA_ASAAS_INBOX_WORKER_SCOPED_AUTHORIZATION: scopedAuthorization,
    });
    expect(result.status).toBe(0);
    expect(result.stdout).not.toContain("acct_mobimedical_prod");
    expect(result.stderr).not.toContain("acct_mobimedical_prod");
  });

  it.each([
    "",
    "not-json",
    JSON.stringify({
      enabled: true,
      empresaId: "8669ed16-61bf-41e1-a95a-35d27ea2972e",
      productId: "wrong-product",
      accountRef: "acct_mobimedical_prod",
    }),
    JSON.stringify({
      enabled: true,
      empresaId: "8669ed16-61bf-41e1-a95a-35d27ea2972e",
      productId: "60b8234a-cc43-4976-81ed-2919b3fde541",
      accountRef: "acct mobimedical prod",
    }),
  ])("rejects a present invalid scoped config rather than using legacy mode: %j", (value) => {
    const result = runSchedulerConfigcheck({
      EVA_ASAAS_INBOX_WORKER_SCOPED_AUTHORIZATION: value,
    });
    expect(result.status).toBe(1);
    expect(result.stderr).toContain(
      "EVA_ASAAS_INBOX_WORKER_SCOPED_AUTHORIZATION deve ser válida e restrita à MobiMedical",
    );
    expect(result.stderr).not.toContain("acct mobimedical prod");
  });
});
