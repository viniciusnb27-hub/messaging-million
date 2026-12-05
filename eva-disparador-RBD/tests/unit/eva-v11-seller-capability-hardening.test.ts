import { describe, expect, it } from "vitest";
import { readFileSync } from "node:fs";

const files = [
  "supabase/migrations/20260808161652_eva_v11_seller_followup_command.sql",
  "supabase/migrations/20260808161737_eva_v11_seller_opportunity_value_command.sql",
  "supabase/migrations/20260808161842_eva_v11_seller_stage_command.sql",
];

describe("EVA V11 seller capability hardening", () => {
  it("never restores legacy admin/c_level wildcard in seller migrations", () => {
    for (const file of files) {
      const sql = readFileSync(file, "utf8");
      expect(sql).not.toContain(
        "select '*' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text in ('admin','c_level'))",
      );
      expect(sql).toContain("'executive.read'");
      expect(sql).toContain("role::text='c_level'");
    }
  });

  it("adds seller capabilities cumulatively without broad wildcard grants", () => {
    const followup = readFileSync(files[0], "utf8");
    const opportunity = readFileSync(files[1], "utf8");
    const stage = readFileSync(files[2], "utf8");
    expect(followup).toContain("'sales.followup.manage'");
    expect(opportunity).toContain("'sales.followup.manage'");
    expect(opportunity).toContain("'sales.proposal.manage'");
    expect(stage).toContain("'sales.followup.manage'");
    expect(stage).toContain("'sales.proposal.manage'");
    expect(stage).toContain("'sales.pipeline.manage'");
  });
});
