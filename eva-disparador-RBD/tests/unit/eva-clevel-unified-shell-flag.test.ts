import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";
import { EVA_V11_FEATURE_FLAGS } from "@/lib/eva/v11/runtime";

const migrationPath = resolve(
  process.cwd(),
  "supabase/migrations/20260821000000_add_clevel_unified_shell_rollback_flag.sql",
);

describe("C-Level unified shell rollback flag", () => {
  it("is registered in runtime and defaults off without enabling tenants", async () => {
    expect(EVA_V11_FEATURE_FLAGS).toContain("eva.clevel_unified_shell");

    const migration = await readFile(migrationPath, "utf8");
    expect(migration).toContain("'eva.clevel_unified_shell', false");
    expect(migration).toContain("on conflict (flag_key) do nothing");
    expect(migration).not.toMatch(
      /eva_admin_set_feature_flag|insert into private\.eva_feature_flag_overrides/i,
    );
  });
});
