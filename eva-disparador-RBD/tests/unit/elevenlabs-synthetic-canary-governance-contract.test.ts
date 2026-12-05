import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const migrationPath =
  "supabase/migrations/20260823213000_eva_voice_elevenlabs_synthetic_canary_governance.sql";

describe("ElevenLabs synthetic canary governance migration", () => {
  it("is tenant-scoped, idempotent, ledgered, and remains external-effect off", async () => {
    const source = await readFile(resolve(process.cwd(), migrationPath), "utf8");

    expect(source).toContain("private.eva_voice_transcription_canary_authorizations");
    expect(source).toContain("references public.crm_empresas(id)");
    expect(source).toContain("unique (empresa_id, idempotency_key_hash)");
    expect(source).toContain("provider_network_allowed boolean not null default false");
    expect(source).toContain("check (provider_network_allowed = false)");
    expect(source).toContain("external_effects_enabled boolean not null default false");
    expect(source).toContain("check (external_effects_enabled = false)");
    expect(source).toContain("insert into public.eva_event_ledger");
    expect(source).toContain("'providerCalled', false");
    expect(source).toContain("'CLEVEL_DECISION'");
  });

  it("never stores raw audio, a transcript, a provider credential, or a media URL", async () => {
    const source = await readFile(resolve(process.cwd(), migrationPath), "utf8");

    expect(source).toContain("synthetic_audio_sha256");
    expect(source).not.toMatch(/audio_(bytes|base64|url)|transcript_text|elevenlabs_api_key/i);
    expect(source).not.toMatch(/https?:\/\/|fetch\s*\(/i);
  });
});
