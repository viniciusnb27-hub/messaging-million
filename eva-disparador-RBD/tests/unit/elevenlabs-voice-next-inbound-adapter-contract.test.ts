import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const migrationPath =
  "supabase/migrations/20260829000400_expose_voice_next_inbound_service_adapter.sql";
const functionPath = "supabase/functions/elevenlabs-voice-control/index.ts";

describe("ElevenLabs next-inbound voice control adapter", () => {
  it("uses the public, service-role-only bridge instead of exposing private RPCs", async () => {
    const [migration, control] = await Promise.all([
      readFile(resolve(process.cwd(), migrationPath), "utf8"),
      readFile(resolve(process.cwd(), functionPath), "utf8"),
    ]);

    expect(migration).toContain("public.eva_voice_transcription_arm_next_inbound_for_actor");
    expect(migration).toContain(
      "private.eva_voice_transcription_egress_arm_next_inbound_for_actor",
    );
    expect(migration).toContain("security definer");
    expect(migration).toContain("set search_path = ''");
    expect(migration).toContain("from public, anon, authenticated");
    expect(migration).toContain("to service_role");
    expect(control).toContain('"eva_voice_transcription_arm_next_inbound_conversation_for_actor"');
    expect(control).toContain("PostgreSQL identifiers are limited to 63 bytes");
    expect(control).not.toContain(
      '"eva_voice_transcription_arm_next_inbound_conversation_for_actor_by_phone"',
    );
    expect(control).not.toContain('"eva_voice_transcription_egress_arm_next_inbound_for_actor"');
  });

  it("preserves the provider-off response contract", async () => {
    const control = await readFile(resolve(process.cwd(), functionPath), "utf8");

    expect(control).toContain("external_effects: false");
    expect(control).not.toMatch(/ELEVENLABS_API_KEY|provider_key|api_key/);
  });
});
