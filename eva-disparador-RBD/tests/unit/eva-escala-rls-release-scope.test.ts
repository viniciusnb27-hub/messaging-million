import fs from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";

const root = path.resolve(__dirname, "../..");
const read = (file: string) => fs.readFileSync(path.join(root, file), "utf8");
const step = (workflow: string, name: string) => {
  const start = workflow.indexOf(`      - name: ${name}`);
  expect(start, `workflow step exists: ${name}`).not.toBe(-1);
  const end = workflow.indexOf("\n      - ", start + 1);
  return workflow.slice(start, end);
};

const scope = "eva_escala_rls_20261019";
const manifestPath = "docs/eden/specs/eva-escala-rls-release-20261019.json";
const migration = "20261020010100_eva_escala_rls_custo.sql";

describe("RLS cost (escala 60 mil) release", () => {
  it("is one migration only, without application or Edge Functions", () => {
    const release = JSON.parse(read(manifestPath));
    expect(release.humanAuthorization.scope.migrations).toEqual([migration]);
    expect(release.domains[scope]).toMatchObject({
      migrationsPrefix: ["20261020010100"],
      edgeFunctions: [],
      application: false,
    });
    expect(release.productionMutationAuthorized).toBe(false);
    expect(fs.existsSync(path.join(root, "supabase/migrations", migration))).toBe(true);
    // Sorts after the latest migration on main when it was written (chip pipeline).
    expect(migration > "20261020000000_").toBe(true);
    expect(read("docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json")).toContain(
      `"${scope}"`,
    );
  });

  it("is guarded in the production workflow as migration-only", () => {
    const workflow = read(".github/workflows/deploy-production.yml");
    expect(workflow).toContain(`- ${scope}`);
    expect(workflow).toContain(`${scope}) ;;`);
    expect(workflow).toContain(`inputs.edge_manifest == '${scope}' && '${scope}'`);
    expect(step(workflow, "Select isolated RLS cost (escala 60 mil) manifest")).toContain(
      manifestPath,
    );
    const guard = step(
      workflow,
      "Require exact RLS cost (escala 60 mil) migration-only release scope",
    );
    expect(guard).toContain(`if: inputs.edge_manifest == '${scope}'`);
    expect(guard).toContain('test "${{ inputs.deploy_edge_functions }}" = false');
    expect(guard).toContain('test "${{ inputs.deploy_application }}" = false');
    expect(
      step(workflow, "Require terminal successful main certification for RLS cost (escala 60 mil)"),
    ).toContain("eva-escala-rls-main-certification.json");
  });

  it("only rewrites policy evaluation, behind the crm_has_empresa_access guard", () => {
    const sql = read(`supabase/migrations/${migration}`);
    const body = sql.replace(/^--.*$/gm, "");
    expect(body).not.toMatch(/\b(drop|create)\s+policy\b/i);
    expect(body).not.toMatch(/\b(insert|update|delete)\s+(into|from)\b/i);
    expect(body).not.toMatch(/\bdisable\s+row\s+level\s+security\b/i);
    expect(body).toContain("raise exception 'crm_has_empresa_access changed");
    expect(body).toContain("raise exception 'policy count changed during the RLS cost rewrite'");
    expect(body).toContain("alter policy %I on %s using (%s) with check (%s)");
    expect(body).toContain("fk.confrelid = 'public.crm_empresas'::regclass");
    expect(body).toContain(
      "revoke all on function private.crm_accessible_empresa_ids() from public, anon;",
    );
    expect(body).toContain("drop function private.eva_escala_rls_rewrite(text, regclass);");
  });
});
