import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const migrationPath =
  "supabase/migrations/20260828224501_eva_voice_clevel_central_provider_control.sql";
const functionPath = "supabase/functions/elevenlabs-voice-control/index.ts";

describe("ElevenLabs single-EVA C-Level control", () => {
  it("replaces the impossible service_role plus auth.uid authoring path", async () => {
    const source = await readFile(resolve(process.cwd(), migrationPath), "utf8");

    expect(source).toContain("private.eva_voice_transcription_egress_prepare_for_actor");
    expect(source).toContain("private.eva_voice_transcription_egress_arm_for_actor");
    expect(source).toContain("private.eva_is_c_level_owner(p_actor_user_id)");
    expect(source).toContain("max_attempts, reason, created_by");
    expect(source).toContain("p_max_attempts, btrim(p_reason), p_actor_user_id");
    expect(source).toContain("armed_by = p_actor_user_id");
    expect(source).toContain(
      "private.eva_voice_transcription_egress_authorize(uuid, uuid, text, text, integer, text)",
    );
    expect(source).toContain("from public, anon, authenticated, service_role");
  });

  it("keeps the central credential out of tenant, device, browser and database payloads", async () => {
    const [migration, endpoint] = await Promise.all([
      readFile(resolve(process.cwd(), migrationPath), "utf8"),
      readFile(resolve(process.cwd(), functionPath), "utf8"),
    ]);

    expect(migration).toContain("external_effects_enabled = false");
    expect(endpoint).toContain('provider_authority: "eva_platform"');
    expect(endpoint).toContain("createServiceClient()");
    expect(endpoint).toContain("handlePreflight(request)");
    expect(endpoint).toContain("const actor = await requireUser(request)");
    expect(endpoint).not.toMatch(/ELEVENLABS_API_KEY|elevenlabs_api_key|provider_key|api_key/);
    expect(migration).not.toMatch(/ELEVENLABS_API_KEY|elevenlabs_api_key|provider_key|api_key/);
  });

  it("exposes only a service-role resolver for capture and preserves closed scope", async () => {
    const source = await readFile(resolve(process.cwd(), migrationPath), "utf8");

    expect(source).toContain("private.eva_voice_transcription_resolve_armed_authorization");
    expect(source).toContain("returns table (authorization_id uuid, synthetic_audio_sha256 text)");
    expect(source).toContain("authorization_row.empresa_id = p_empresa_id");
    expect(source).toContain("authorization_row.device_id = p_device_id");
    expect(source).toContain("authorization_row.idempotency_key_hash = p_idempotency_key_hash");
    expect(source).toContain("authorization_row.used_attempts < authorization_row.max_attempts");
    expect(source).toContain("to service_role");
  });
});
