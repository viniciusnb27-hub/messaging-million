import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("voice transcription durable dispatch", () => {
  it("uses the service scheduler rather than an inbound Edge-to-Edge call", async () => {
    const [scheduler, webhook] = await Promise.all([
      readProjectFile("scripts/eva-scheduler.mjs"),
      readProjectFile("supabase/functions/uazapi-webhook/index.ts"),
    ]);

    expect(scheduler).toContain('"voice-transcription-worker"');
    expect(scheduler).toContain('jobs.push("voice-transcription-worker")');
    expect(webhook).toContain("uazapi_webhook_voice_job_captured");
    expect(webhook).not.toContain("deliverVoiceJobToWorker");
    expect(webhook).not.toContain("voice_worker_service_credential_unavailable");
  });

  it("lets an envelope-free scheduler invocation claim its configured bounded batch", async () => {
    const worker = await readProjectFile("supabase/functions/voice-transcription-worker/index.ts");

    expect(worker).toContain("const claimLimit = body.media_envelopes.length");
    expect(worker).toContain(": body.limit;");
    expect(worker).toContain("p_limit: claimLimit");
    expect(worker).toContain('"eva_voice_claim_durable_uazapi_jobs"');
  });

  it("isolates scheduler claims to durable UAZAPI jobs", async () => {
    const migration = await readProjectFile(
      "supabase/migrations/20260829201625_voice_durable_uazapi_claim.sql",
    );

    expect(migration).toContain("job_row.provider = 'uazapi'");
    expect(migration).toContain("job_row.provider_message_reference");
    expect(migration).toContain("for update of job_row skip locked");
    expect(migration).toContain("auth.role() is distinct from 'service_role'");
    expect(migration).toContain("from public, anon, authenticated");
    expect(migration).toContain("to service_role");
  });
});
