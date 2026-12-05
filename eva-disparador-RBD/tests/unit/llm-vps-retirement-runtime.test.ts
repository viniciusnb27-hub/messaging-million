import {
  chmodSync,
  lstatSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  readdirSync,
  symlinkSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { spawnSync } from "node:child_process";
import { describe as vitestDescribe, expect, it } from "vitest";
import { skipWithoutPosix } from "../host-capabilities";

const describe = vitestDescribe.skipIf(skipWithoutPosix());

const scriptPath = resolve(process.cwd(), "scripts/retire-llm-vps-runtime.sh");

function fixture() {
  const root = mkdtempSync(join(tmpdir(), "eva-llm-retirement-"));
  const production = join(root, "production");
  const runtimeEnv = join(production, "runtime.env");
  const schedulerEnv = join(production, "scheduler.env");
  mkdirSync(production);
  return { root, runtimeEnv, schedulerEnv };
}

function runRetirement(root: string) {
  return spawnSync("bash", [scriptPath], {
    cwd: process.cwd(),
    env: { ...process.env, EVA_ROOT: root },
    encoding: "utf8",
  });
}

describe("LLM VPS runtime retirement", () => {
  it("disables the local mode while preserving unrelated values and file metadata", () => {
    const { root, runtimeEnv, schedulerEnv } = fixture();
    writeFileSync(runtimeEnv, "API_SECRET=fake-secret\nEVA_LLM_CHAT_MODE=local\nKEEP=yes\n");
    writeFileSync(
      schedulerEnv,
      "SCHEDULER_SECRET=fake-scheduler-secret\nEVA_LLM_CHAT_MODE=shadow\n",
    );
    chmodSync(runtimeEnv, 0o640);
    const originalStat = lstatSync(runtimeEnv);

    const result = runRetirement(root);

    expect(result.status).toBe(0);
    expect(readFileSync(runtimeEnv, "utf8")).toBe(
      "API_SECRET=fake-secret\nKEEP=yes\nEVA_LLM_CHAT_MODE=disabled\n",
    );
    expect(readFileSync(schedulerEnv, "utf8")).toBe(
      "SCHEDULER_SECRET=fake-scheduler-secret\nEVA_LLM_CHAT_MODE=disabled\n",
    );
    expect(lstatSync(runtimeEnv).mode & 0o777).toBe(0o640);
    expect(lstatSync(runtimeEnv).uid).toBe(originalStat.uid);
    expect(lstatSync(runtimeEnv).gid).toBe(originalStat.gid);
    expect(result.stdout).not.toContain("fake-secret");
    expect(
      readdirSync(join(root, "production")).filter((name) => name.includes("pre-llm-retirement")),
    ).toHaveLength(2);
    expect(
      readdirSync(join(root, "production"))
        .filter((name) => name.includes("pre-llm-retirement"))
        .every((name) => (lstatSync(join(root, "production", name)).mode & 0o777) === 0o600),
    ).toBe(true);
  });

  it("removes duplicate exact mode keys and creates no backup on a second run", () => {
    const { root, runtimeEnv, schedulerEnv } = fixture();
    writeFileSync(runtimeEnv, "X=1\nEVA_LLM_CHAT_MODE=local\nEVA_LLM_CHAT_MODE=disabled\n");

    const first = runRetirement(root);
    expect(first.status).toBe(0);
    expect(readFileSync(runtimeEnv, "utf8")).toBe("X=1\nEVA_LLM_CHAT_MODE=disabled\n");
    const filesAfterFirstRun = readdirSync(join(root, "production"));

    const second = runRetirement(root);
    expect(second.status).toBe(0);
    expect(second.stdout).toContain("ALREADY_DISABLED");
    expect(readdirSync(join(root, "production"))).toEqual(filesAfterFirstRun);
    expect(lstatSync(schedulerEnv, { throwIfNoEntry: false })).toBeUndefined();
  });

  it("updates only the scheduler file when runtime is already uniquely disabled", () => {
    const { root, runtimeEnv, schedulerEnv } = fixture();
    writeFileSync(runtimeEnv, "EVA_LLM_CHAT_MODE=disabled\n");
    writeFileSync(schedulerEnv, "EVA_LLM_CHAT_MODE=local\n");

    const result = runRetirement(root);

    expect(result.status).toBe(0);
    expect(readFileSync(runtimeEnv, "utf8")).toBe("EVA_LLM_CHAT_MODE=disabled\n");
    expect(readFileSync(schedulerEnv, "utf8")).toBe("EVA_LLM_CHAT_MODE=disabled\n");
    expect(
      readdirSync(join(root, "production")).filter((name) => name.startsWith("runtime.env.pre-")),
    ).toHaveLength(0);
    expect(
      readdirSync(join(root, "production")).filter((name) => name.startsWith("scheduler.env.pre-")),
    ).toHaveLength(1);
  });

  it("rejects a symlinked required runtime environment without changing its target", () => {
    const { root, runtimeEnv } = fixture();
    const target = join(root, "outside.env");
    writeFileSync(target, "EVA_LLM_CHAT_MODE=local\n");
    symlinkSync(target, runtimeEnv);

    const result = runRetirement(root);

    expect(result.status).not.toBe(0);
    expect(result.stderr).toContain("RUNTIME_ENV_NOT_REGULAR_FILE");
    expect(readFileSync(target, "utf8")).toBe("EVA_LLM_CHAT_MODE=local\n");
  });

  it("requires runtime.env even when scheduler.env is absent", () => {
    const { root } = fixture();
    const result = runRetirement(root);

    expect(result.status).not.toBe(0);
    expect(result.stderr).toContain("RUNTIME_ENV_MISSING");
  });

  it("updates runtime when scheduler.env does not exist", () => {
    const { root, runtimeEnv } = fixture();
    writeFileSync(runtimeEnv, "EVA_LLM_CHAT_MODE=local\n");

    const result = runRetirement(root);

    expect(result.status).toBe(0);
    expect(readFileSync(runtimeEnv, "utf8")).toBe("EVA_LLM_CHAT_MODE=disabled\n");
  });
});
