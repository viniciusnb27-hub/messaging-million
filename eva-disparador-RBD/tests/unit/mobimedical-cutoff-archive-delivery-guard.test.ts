import { describe, expect, it } from "vitest";
import { readFile } from "node:fs/promises";
import { resolve } from "node:path";

describe("MobiMedical cutoff archive delivery guard", () => {
  it("retains any conversation whose provider delivery is still unreconciled", async () => {
    const sql = await readFile(
      resolve(
        process.cwd(),
        "supabase/migrations/20260911162219_eva_cutoff_archive_excludes_unreconciled_delivery.sql",
      ),
      "utf8",
    );
    expect(sql).toContain(
      "cutoff_outbox.status in (''pending'', ''sending'', ''delivery_unknown'')",
    );
    expect(sql).toContain("cutoff_outbox.conversation_id = conversations.id");
    expect(sql).toContain("history_cutoff_archive_definition_unexpected");
  });
});
