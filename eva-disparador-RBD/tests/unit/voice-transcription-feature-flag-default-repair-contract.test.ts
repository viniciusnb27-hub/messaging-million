import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const migrationPath =
  "supabase/migrations/20260828235119_eva_voice_transcription_feature_flag_default_repair.sql";

describe("voice transcription feature flag default repair", () => {
  it("seeds only the central EVA flag and keeps it disabled", async () => {
    const source = await readFile(resolve(process.cwd(), migrationPath), "utf8");

    expect(source).toContain("insert into private.eva_feature_flag_defaults (flag_key, enabled)");
    expect(source).toMatch(/values\s*\(\s*'eva\.voice_transcription'\s*,\s*false\s*\)/i);
    expect(source).toContain("on conflict (flag_key) do update");
    expect(source).toContain("set enabled = false");
    expect(source).not.toMatch(/values\s*\([^)]*true/i);
    expect(source).not.toMatch(/external_effects_enabled\s*=\s*true/i);
  });
});
