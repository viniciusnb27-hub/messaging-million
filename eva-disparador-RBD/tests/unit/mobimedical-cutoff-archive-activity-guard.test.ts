import { describe, expect, it } from "vitest";
import { readFile } from "node:fs/promises";
import { resolve } from "node:path";

describe("MobiMedical cutoff archive activity guard", () => {
  it("keeps a historical conversation operational if it has newer messages", async () => {
    const sql = await readFile(
      resolve(
        process.cwd(),
        "supabase/migrations/20260911161958_eva_cutoff_archive_requires_no_new_activity.sql",
      ),
      "utf8",
    );
    expect(sql).toContain("cutoff_message.created_at >= p_cutoff_at");
    expect(sql).toContain("cutoff_message.conversation_id = conversations.id");
    expect(sql).toContain("history_cutoff_archive_definition_unexpected");
  });
});
