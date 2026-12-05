import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const read = (path: string) => readFileSync(path, "utf8");
const BOUNDARY_MIGRATION =
  "supabase/migrations/20260826203553_eva_c_level_single_owner_authority.sql";

describe("Eden brain authorization boundary", () => {
  it("keeps the owner C-Level boundary in the database", () => {
    const tightening = read(BOUNDARY_MIGRATION);
    expect(tightening).toContain("private.eva_is_c_level_owner");
    expect(tightening).toContain("legacy templates and overrides cannot mint it");
  });

  it("keeps Eden authorization helpers private and browser-safe", () => {
    const tightening = read(BOUNDARY_MIGRATION);
    expect(tightening).toContain("security definer");
    expect(tightening).toContain("set search_path = pg_catalog, public, private");
    expect(tightening).toContain(
      "revoke all on function private.eva_eden_can_read(uuid) from public",
    );
  });
});
