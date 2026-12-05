import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const migrationPath =
  "supabase/migrations/20260831040000_reconcile_voice_next_inbound_by_phone_rpc.sql";

describe("EVA next-inbound by-phone RPC reconciliation", () => {
  it("recreates only the governed service-role bridge and refreshes Data API", async () => {
    const migration = await readFile(resolve(process.cwd(), migrationPath), "utf8");

    expect(migration).toContain(
      "create or replace function private.eva_voice_transcription_arm_next_inbound_conversation_for_actor_by_phone",
    );
    expect(migration).toContain(
      "create or replace function public.eva_voice_transcription_arm_next_inbound_conversation_for_actor_by_phone",
    );
    expect(migration).toContain("private.eva_is_c_level_owner");
    expect(migration).toContain("conversation.campaign_id is null");
    expect(migration).toContain("conversation.blast_contact_id is null");
    expect(migration).toContain("from public, anon, authenticated");
    expect(migration).toContain("to service_role");
    expect(migration).toContain("notify pgrst, 'reload schema'");
    expect(migration).not.toMatch(/fetch\s*\(|https?:\/\//i);
  });
});
