import { spawn } from "node:child_process";
import { mkdtempSync, readFileSync } from "node:fs";
import { createServer } from "node:http";
import type { AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { describe, expect, it } from "vitest";

const schedulerPath = resolve(process.cwd(), "scripts/eva-scheduler.mjs");

describe("scheduler concurrency", () => {
  it("keeps polling a fast job while a slow job is still running", async () => {
    const calls: Record<string, number> = {};
    const server = createServer((request, response) => {
      const job = request.url?.split("/").pop() ?? "";
      calls[job] = (calls[job] ?? 0) + 1;
      // The voice worker hangs past two scheduler ticks; agent replies answer at once.
      const delay = job === "voice-transcription-worker" ? 11_000 : 0;
      setTimeout(() => {
        response.writeHead(200, { "content-type": "application/json" });
        response.end("{}");
      }, delay);
    });
    await new Promise<void>((done) => server.listen(0, "127.0.0.1", done));
    const { port } = server.address() as AddressInfo;
    const stateFile = join(mkdtempSync(join(tmpdir(), "eva-scheduler-")), "state.json");

    const child = spawn(process.execPath, [schedulerPath, "run"], {
      env: {
        ...process.env,
        SUPABASE_URL: `http://127.0.0.1:${port}`,
        SUPABASE_SERVICE_ROLE_KEY: "service-role",
        EVA_SCHEDULER_SHARED_SECRET: "scheduler-secret",
        AGENT_REPLIES_ENABLED: "true",
        EVA_SCHEDULER_INTERVAL_MS: "5000",
        EVA_SCHEDULER_STATE_FILE: stateFile,
      },
      stdio: "ignore",
    });
    try {
      await new Promise((done) => setTimeout(done, 10_500));
      // Ticks at ~0, 5 and 10 s: agent replies are polled on each one, the hung
      // voice worker is not started again while its first call is in flight.
      expect(calls["process-message-worker"]).toBeGreaterThanOrEqual(2);
      expect(calls["voice-transcription-worker"]).toBe(1);
      const state = JSON.parse(readFileSync(stateFile, "utf8"));
      expect(Date.now() - state.updatedAt).toBeLessThan(7_000);
      expect(state.jobs["process-message-worker"].lastStatus).toBe("success");
    } finally {
      child.kill("SIGTERM");
      server.closeAllConnections();
      await new Promise((done) => server.close(done));
    }
  }, 30_000);
});
