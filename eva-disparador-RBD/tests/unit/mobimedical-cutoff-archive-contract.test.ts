import { describe, expect, it } from "vitest";
import { readFile } from "node:fs/promises";
import { resolve } from "node:path";

const migration = () =>
  readFile(
    resolve(
      process.cwd(),
      "supabase/migrations/20260911161616_eva_selective_conversation_cutoff_archive.sql",
    ),
    "utf8",
  );

describe("MobiMedical selective conversation cutoff archive", () => {
  it("archives only an explicit historical cutoff through a governed command", async () => {
    const sql = await migration();
    expect(sql).toContain("eva_conversation_history_cutoff_archive_for_actor");
    expect(sql).toContain("history_cutoff_archive_c_level_service_required");
    expect(sql).toContain("coalesce(last_message_at, created_at) < p_cutoff_at");
    expect(sql).toContain("history_cutoff_archive_snapshot_changed");
    expect(sql).toContain("CONVERSATION_CUTOFF_ARCHIVE");
    expect(sql).toContain("externalEffects', false");
  });

  it("preserves CRM records and makes the archive recoverable without rearming work", async () => {
    const sql = await migration();
    expect(sql).toContain("leadsChanged', false");
    expect(sql).toContain("preservedMessages");
    expect(sql).toContain("history_cutoff_archived");
    expect(sql).toContain("eva_conversation_history_cutoff_restore_for_actor");
    expect(sql).toContain("history_cutoff_restore_new_conversation_conflict");
    expect(sql).toContain("oldJobsRearmed', false");
  });
});
