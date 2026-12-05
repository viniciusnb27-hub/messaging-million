import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const migrationPath = resolve(
  process.cwd(),
  "supabase/migrations/20260826232953_eva_llm_crm_read_context.sql",
);
const migration = readFileSync(migrationPath, "utf8");
const executableMigration = migration
  .split("\n")
  .filter((line) => !line.trimStart().startsWith("--"))
  .join("\n");

describe("EVA LLM aggregate CRM context migration", () => {
  it("keeps the privileged aggregate reader tenant- and owner-gated", () => {
    expect(migration).toContain("security definer");
    expect(migration).toContain("set search_path = pg_catalog, public, private");
    expect(migration).toContain("public.eva_my_runtime_context(p_empresa_id)");
    expect(migration).toContain("ownerCLevel");
    expect(migration).toContain("lead.empresa_id = p_empresa_id");
    expect(migration).toContain("pipeline.empresa_id = p_empresa_id");
    expect(migration).toContain("stage.empresa_id = p_empresa_id");
    expect(migration).toContain(
      "revoke all on function public.eva_llm_crm_read_context(uuid) from public, anon",
    );
    expect(migration).toContain(
      "grant execute on function public.eva_llm_crm_read_context(uuid) to authenticated",
    );
  });

  it("returns counts only, never tenant-controlled labels, IDs, or lead PII", () => {
    for (const forbiddenField of [
      "'empresaId'",
      "'pipelineId'",
      "'pipelineName'",
      "'stageId'",
      "'stageName'",
      "contact_name",
      "contact_number",
      "primary_email",
      "notes",
    ]) {
      expect(executableMigration).not.toContain(forbiddenField);
    }
    expect(migration).toContain("'activeLeadCount'");
    expect(migration).toContain("'totalLeadCount'");
    expect(migration).toContain("'pipelineCount'");
    expect(migration).toContain("'stageCount'");
  });

  it("is read-only and avoids model-context amplification from pipeline joins", () => {
    expect(migration).toContain("stable");
    expect(migration).not.toMatch(/\b(insert|update|delete)\b/i);
    expect(migration).not.toContain("jsonb_agg");
  });
});
