import { describe, expect, it } from "vitest";
import { readFile } from "node:fs/promises";
import { resolve } from "node:path";

const migrationPath = resolve(
  process.cwd(),
  "supabase/migrations/20260829233748_continuous_receptive_voice_scope.sql",
);

describe("continuous receptive voice scope", () => {
  it("derives one short-lived transcription authorization from an active receptive channel", async () => {
    const sql = await readFile(migrationPath, "utf8");

    expect(sql).toContain("authorization_mode = 'receptive_inbound'");
    expect(sql).toContain("scope.route_kind = 'spontaneous_inbound'");
    expect(sql).toContain("scope.conversation_id is null");
    expect(sql).toContain("conversation.campaign_id is null");
    expect(sql).toContain("agent.type = 'receptive'");
    expect(sql).toContain("'whatsapp_agent_reply', p_empresa_id");
    expect(sql).toContain("now() + interval '15 minutes'");
    expect(sql).toContain("external_effects_enabled, reason");
  });

  it("keeps the public resolver sealed to service role and preserves one-shot scopes", async () => {
    const sql = await readFile(migrationPath, "utf8");

    expect(sql).toContain("auth.role() is distinct from 'service_role'");
    expect(sql).toContain(
      "private.eva_voice_transcription_resolve_armed_authorization_for_inbound",
    );
    expect(sql).toContain("private.eva_voice_resolve_receptive_inbound_authorization");
    expect(sql).toContain("from public, anon, authenticated");
    expect(sql).toContain("to service_role");
  });
});
