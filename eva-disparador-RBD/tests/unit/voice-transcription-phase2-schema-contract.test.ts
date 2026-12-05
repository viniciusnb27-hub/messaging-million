import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const migrationPath =
  "supabase/migrations/20260828201500_private_voice_transcription_phase2_lifecycle.sql";

describe("voice transcription phase 2 schema contract", () => {
  it("adds a durable, idempotent, claimable lifecycle without rewriting capture", async () => {
    const source = await readFile(resolve(process.cwd(), migrationPath), "utf8");

    expect(source).toContain("alter table private.eva_voice_transcription_jobs");
    expect(source).toContain("add column if not exists incoming_message_id uuid");
    expect(source).toContain("add column if not exists conversation_id uuid");
    expect(source).toContain("add column if not exists agent_id uuid");
    expect(source).toContain("add column if not exists attempt_count integer not null default 0");
    expect(source).toContain("for update of job_row skip locked");
    expect(source).toContain("eva_voice_transcription_claim_jobs");
    expect(source).toContain("eva_voice_transcription_mark_succeeded");
    expect(source).toContain("eva_voice_transcription_mark_retryable");
    expect(source).toContain("eva_voice_transcription_mark_skipped");
    expect(source).toContain("unique index if not exists eva_voice_transcription_jobs_message_key");
    expect(source).toContain("job_row.claim_token = p_claim_token");
    expect(source).toContain("attempt_count = job_row.attempt_count + 1");
  });

  it("keeps tenant/device references and human takeover inputs closed", async () => {
    const source = await readFile(resolve(process.cwd(), migrationPath), "utf8");

    expect(source).toContain("private.eva_voice_transcription_egress_authorizations");
    expect(source).toContain("device_id uuid not null references public.devices");
    expect(source).toContain("assignment_row.released_at is null");
    expect(source).toContain("transcription_egress_authorized boolean not null default false");
    expect(source).toContain("external_effects_enabled boolean not null default false");
    expect(source).toContain("check (external_effects_enabled = false)");
    expect(source).toContain("state = 'armed' and transcription_egress_authorized = true");
    expect(source).toContain("voice_transcription_egress_device_empresa_mismatch");
    expect(source).toContain("voice_transcription_egress_device_released");
  });

  it("does not persist raw media, transcript, URLs, or credentials", async () => {
    const source = await readFile(resolve(process.cwd(), migrationPath), "utf8");

    expect(source).not.toMatch(
      /(audio_(bytes|base64|url)|media_(url|bytes|base64)|transcript_text|elevenlabs_api_key|xi-api-key)/i,
    );
    expect(source).not.toMatch(/https?:\/\/|fetch\s*\(/i);
    expect(source).toContain("revoke all on private.eva_voice_transcription_egress_authorizations");
  });
});
