import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const migrationPath =
  "supabase/migrations/20260828190000_private_voice_transcription_job_capture.sql";

describe("voice transcription job capture migration", () => {
  it("is tenant-device scoped, idempotent, and cannot authorize processing", async () => {
    const source = await readFile(resolve(process.cwd(), migrationPath), "utf8");

    expect(source).toContain("private.eva_voice_transcription_jobs");
    expect(source).toContain("unique (empresa_id, device_id, idempotency_key_hash)");
    expect(source).toContain("public.device_empresa_assignments");
    expect(source).toContain("assignment_row.released_at is null");
    expect(source).toContain("voice_transcription_device_empresa_mismatch");
    expect(source).toContain("provider_network_allowed boolean not null default false");
    expect(source).toContain("check (provider_network_allowed = false)");
    expect(source).toContain("external_effects_enabled boolean not null default false");
    expect(source).toContain("check (external_effects_enabled = false)");
    expect(source).toContain("state text not null default 'captured' check (state = 'captured')");
  });

  it("keeps media, transcript, provider endpoints, and credentials out of the job row", async () => {
    const source = await readFile(resolve(process.cwd(), migrationPath), "utf8");

    expect(source).not.toMatch(
      /(audio_(bytes|base64|url)|media_(url|bytes|base64)|transcript_text|elevenlabs_api_key)/i,
    );
    expect(source).not.toMatch(/https?:\/\/|fetch\s*\(/i);
    expect(source).toContain("revoke all on private.eva_voice_transcription_jobs");
  });
});
