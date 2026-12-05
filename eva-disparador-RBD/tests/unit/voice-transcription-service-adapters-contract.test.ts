import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

const migrationPath = "supabase/migrations/20260829000500_expose_voice_worker_service_adapters.sql";

describe("voice transcription service adapters", () => {
  it("keeps every Edge-used private RPC behind a public service-role-only adapter", async () => {
    const source = await readProjectFile(migrationPath);
    const operations = [
      "capture_job",
      "record_provider_reference",
      "resolve_armed_authorization_for_inbound",
      "link_job",
      "claim_jobs",
      "mark_succeeded",
      "mark_retryable",
      "mark_skipped",
      "egress_consume",
    ];
    for (const operation of operations) {
      expect(source).toContain(`public.eva_voice_transcription_service_${operation}`);
      expect(source).toContain(`private.eva_voice_transcription_${operation}`);
    }
    expect(source).toContain("auth.role() is distinct from 'service_role'");
    expect(source).toContain("from public, anon, authenticated");
    expect(source).toContain("to service_role");
    expect(source).not.toContain(
      "grant execute on function public.eva_voice_transcription_service_capture_job(uuid, uuid, text, text, bigint) to anon",
    );
  });

  it("routes capture and worker calls through the public adapters without opening provider effects", async () => {
    const [capture, worker] = await Promise.all([
      readProjectFile("supabase/functions/_shared/voice-transcription-capture.ts"),
      readProjectFile("supabase/functions/voice-transcription-worker/index.ts"),
    ]);
    expect(capture).toContain('"eva_voice_transcription_service_capture_job"');
    expect(capture).toContain("eva_voice_capture_resolve_conversation");
    expect(worker).toContain('"eva_voice_transcription_service_claim_jobs"');
    expect(worker).toContain('"eva_voice_claim_durable_uazapi_jobs"');
    expect(worker).toContain("eva_voice_transcription_service_egress_consume");
    expect(worker).toContain("networkAllowed: true");
    expect(migrationPath).not.toContain("ELEVENLABS_API_KEY");
  });
});
