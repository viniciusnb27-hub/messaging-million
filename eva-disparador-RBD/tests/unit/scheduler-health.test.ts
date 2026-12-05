import { mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { spawnSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const schedulerPath = resolve(process.cwd(), "scripts/eva-scheduler.mjs");
const schedulerSource = readFileSync(schedulerPath, "utf8");

function runScheduler(args: string[], env: NodeJS.ProcessEnv) {
  return spawnSync(process.execPath, [schedulerPath, ...args], {
    cwd: process.cwd(),
    env,
    encoding: "utf8",
  });
}

function writeSchedulerState(state: unknown) {
  const directory = mkdtempSync(join(tmpdir(), "eva-scheduler-"));
  const stateFile = join(directory, "state.json");
  writeFileSync(stateFile, JSON.stringify(state), "utf8");
  return stateFile;
}

describe("scheduler health contract", () => {
  it("bounds reactive-message work to one job and gives it a configurable health budget", () => {
    expect(schedulerSource).toContain("DEFAULT_REQUEST_TIMEOUT_MS = 60_000");
    expect(schedulerSource).toContain("MIN_REQUEST_TIMEOUT_MS = 30_000");
    expect(schedulerSource).toContain("EVA_SCHEDULER_REQUEST_TIMEOUT_MS");
    expect(schedulerSource).toContain('job === "process-message-worker" ? { limit: 1 } : {}');
  });

  it("keeps first-access OTP polling default-off and gated independently from OTP delivery", () => {
    expect(schedulerSource).toContain('env.EVA_PATIENT_FIRST_ACCESS_OTP_WORKER_ENABLED === "true"');
    expect(schedulerSource).toContain('"eva-patient-first-access-otp-worker"');
    expect(schedulerSource).toContain("patientFirstAccessOtpWorkerEnabled");
    expect(schedulerSource).toContain("EVA_PATIENT_FIRST_ACCESS_OTP_WORKER_INTERVAL_MS");
    expect(schedulerSource).not.toContain("EVA_PATIENT_FIRST_ACCESS_OTP_DELIVERY_ENABLED");
  });

  it("validates deployment configuration without requiring runtime state", () => {
    const result = runScheduler(["configcheck"], {
      ...process.env,
      SUPABASE_URL: "https://project.supabase.co",
      SUPABASE_SERVICE_ROLE_KEY: "service-role",
      EVA_SCHEDULER_SHARED_SECRET: "scheduler-secret",
      EVA_INTERNAL_REQUEST_SECRET: "internal-secret",
      EVA_SCHEDULER_STATE_FILE: join(tmpdir(), "state-does-not-exist.json"),
    });

    expect(result.status).toBe(0);
  });

  it("fails the healthcheck when an enabled job most recently failed", () => {
    const stateFile = writeSchedulerState({
      updatedAt: Date.now(),
      intervalMs: 5_000,
      jobs: {
        "process-message-worker": {
          enabled: true,
          lastStatus: "failure",
          lastFailureAt: new Date().toISOString(),
        },
        "blast-processor": {
          enabled: false,
          lastStatus: "disabled",
        },
      },
    });

    const result = runScheduler(["healthcheck"], {
      ...process.env,
      EVA_SCHEDULER_STATE_FILE: stateFile,
    });

    expect(result.status).toBe(1);
    expect(result.stderr).toContain("Job do agendador com problema");
  });

  it("passes the healthcheck only when every enabled job has a recent success", () => {
    const stateFile = writeSchedulerState({
      updatedAt: Date.now(),
      intervalMs: 5_000,
      jobs: {
        "process-message-worker": {
          enabled: true,
          lastStatus: "success",
          lastSuccessAt: new Date().toISOString(),
        },
        "blast-processor": {
          enabled: false,
          lastStatus: "disabled",
        },
        "data-retention-worker": {
          enabled: true,
          lastStatus: "success",
          lastSuccessAt: new Date().toISOString(),
        },
      },
    });

    const result = runScheduler(["healthcheck"], {
      ...process.env,
      EVA_SCHEDULER_STATE_FILE: stateFile,
    });

    expect(result.status).toBe(0);
  });

  it("starts with the service credential even when an obsolete internal secret is absent", () => {
    const result = runScheduler(["configcheck"], {
      ...process.env,
      SUPABASE_URL: "https://project.supabase.co",
      SUPABASE_SERVICE_ROLE_KEY: "service-role",
      EVA_SCHEDULER_SHARED_SECRET: "scheduler-secret",
      OUTBOUND_MESSAGES_ENABLED: "false",
    });

    expect(result.status).toBe(0);
  });
});
