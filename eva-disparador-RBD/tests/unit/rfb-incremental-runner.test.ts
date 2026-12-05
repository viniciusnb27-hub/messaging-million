import { createHash } from "node:crypto";
import { chmod, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { spawnSync } from "node:child_process";
import { afterEach, beforeEach, describe as vitestDescribe, expect, it } from "vitest";
import { skipWithoutPosix } from "../host-capabilities";

const describe = vitestDescribe.skipIf(skipWithoutPosix());

const runner = resolve("scripts/rfb-incremental/ops/rfb-incremental-runner.sh");
const runId = "123e4567-e89b-42d3-a456-426614174000";
let work = "";
let writer = "";
let writerHash = "";

async function installWriter(source: string) {
  await writeFile(writer, source, "utf8");
  await chmod(writer, 0o700);
  writerHash = createHash("sha256").update(source).digest("hex");
}

beforeEach(async () => {
  work = await mkdtemp(join(tmpdir(), "eva-rfb-runner-"));
  writer = join(work, "fake-writer.sh");
  const source = `#!/usr/bin/env bash
set -Eeuo pipefail
mode="\${1#--}"
run_id="$3"
printf '{"schema_version":1,"run_id":"%s","mode":"%s","status":"validated","started_at":"2026-08-30T20:00:00Z","finished_at":"2026-08-30T20:01:00Z","counts":{"rows_read":1,"inserted":0,"updated":0,"unchanged":1}}\\n' "$run_id" "$mode"
`;
  await installWriter(source);
});

afterEach(async () => {
  await rm(work, { recursive: true, force: true });
});

function run(extra: Record<string, string> = {}) {
  return spawnSync("bash", [runner], {
    encoding: "utf8",
    env: {
      PATH: process.env.PATH ?? "",
      RFB_MODE: "preflight",
      RFB_RUN_ID: runId,
      RFB_WRITER_BIN: writer,
      RFB_WRITER_SHA256: writerHash,
      RFB_RECEIPT_DIR: join(work, "receipts"),
      ...extra,
    },
  });
}

describe("RFB incremental deploy runner", () => {
  it("validates the immutable writer and stores a redacted receipt", async () => {
    const result = run();
    expect(result.status, result.stderr).toBe(0);
    expect(result.stdout).toContain("RFB_PREFLIGHT_RECEIPT=");
    const receipt = JSON.parse(await readFile(join(work, "receipts", `${runId}.json`), "utf8"));
    expect(receipt).toMatchObject({ schema_version: 1, run_id: runId, mode: "preflight" });
    expect(receipt).not.toHaveProperty("payload");
    expect(receipt).not.toHaveProperty("dsn");
  });

  it("blocks apply until both owner gates and the Cofre DSN exist", () => {
    expect(run({ RFB_MODE: "apply" }).status).toBe(19);
    expect(run({ RFB_MODE: "apply", RFB_INGESTION_ENABLED: "true" }).status).toBe(20);
    expect(
      run({
        RFB_MODE: "apply",
        RFB_INGESTION_ENABLED: "true",
        RFB_APPLY_AUTHORIZED: "true",
      }).status,
    ).toBe(21);
  });

  it("blocks a writer whose digest does not match", () => {
    expect(run({ RFB_WRITER_SHA256: "0".repeat(64) }).status).toBe(26);
  });

  it("rejects apply without an applied receipt and never overwrites a run receipt", () => {
    expect(
      run({
        RFB_MODE: "apply",
        RFB_INGESTION_ENABLED: "true",
        RFB_APPLY_AUTHORIZED: "true",
        RFB_COFRE_DSN: "postgresql://synthetic.invalid/db",
      }).status,
    ).toBe(30);
    expect(run().status).toBe(0);
    expect(run().status).toBe(31);
  });

  it("rejects multiple JSON documents and nested unsafe fields", async () => {
    const unsafeWriter = `#!/usr/bin/env bash
set -Eeuo pipefail
mode="\${1#--}"
run_id="$3"
printf '{"schema_version":1,"run_id":"%s","mode":"%s","status":"validated","started_at":"2026-08-30T20:00:00Z","finished_at":"2026-08-30T20:01:00Z","counts":{"rows_read":1,"inserted":0,"updated":0,"unchanged":1},"meta":{"dsn":"secret"}}\\n{}\\n' "$run_id" "$mode"
`;
    await installWriter(unsafeWriter);
    expect(run().status).toBe(30);
  });
});
