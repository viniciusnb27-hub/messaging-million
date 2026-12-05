import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const migrationPath =
  "supabase/migrations/20260829000700_voice_next_inbound_conversation_scope.sql";

describe("voice next-inbound conversation scope", () => {
  it("pins the LID-safe canary to conversation, device, empresa, TTL, and one attempt", async () => {
    const source = await readFile(resolve(process.cwd(), migrationPath), "utf8");

    expect(source).toContain("add column if not exists conversation_id uuid");
    expect(source).toContain("'next_inbound_conversation'");
    expect(source).toContain("conversation_id is not null");
    expect(source).toContain("max_attempts = 1");
    expect(source).toContain("external_effects_enabled = false");
    expect(source).toContain("c.id = a.conversation_id");
    expect(source).toContain("c.device_id = p_device_id");
    expect(source).toContain("a.conversation_id = p_conversation_id");
    expect(source).toContain("assignment.empresa_id = p_empresa_id");
  });

  it("keeps the service adapter private to Edge service role and resolves the reviewed UI phone before provider LID capture", async () => {
    const source = await readFile(resolve(process.cwd(), migrationPath), "utf8");

    expect(source).toContain(
      "public.eva_voice_transcription_service_resolve_armed_authorization_for_inbound",
    );
    expect(source).toContain("auth.role() is distinct from 'service_role'");
    expect(source).toContain("from public, anon, authenticated");
    expect(source).toContain("to service_role");
    expect(source).toContain("p_conversation_id uuid");
    expect(source).toContain("phone_hash is null");
    expect(source).toContain("arm_next_inbound_conversation_for_actor_by_phone");
    expect(source).toContain("eva_canonical_blast_contact_phone_strict(c.contact_number)");
  });
});
