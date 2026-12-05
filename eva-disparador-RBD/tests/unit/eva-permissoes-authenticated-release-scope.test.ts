import fs from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";

const root = path.resolve(__dirname, "../..");
const read = (file: string) => fs.readFileSync(path.join(root, file), "utf8");

const scope = "eva_permissoes_authenticated_20261020";
const manifestPath = "docs/eden/specs/eva-permissoes-authenticated-release-20261020.json";
const migration = "20261020240000_eva_permissoes_authenticated.sql";

describe("authenticated permissions release", () => {
  it("is one migration, without application or Edge Functions", () => {
    const release = JSON.parse(read(manifestPath));
    expect(release.humanAuthorization.scope.migrations).toEqual([migration]);
    expect(release.humanAuthorization.scope.application).toBe(false);
    expect(Object.keys(release.domains)).toEqual([scope]);
    expect(release.domains[scope]).toMatchObject({
      migrationsPrefix: ["20261020240000"],
      migrations: [migration],
      edgeFunctions: [],
      application: false,
    });
    expect(release.productionMutationAuthorized).toBe(false);
    expect(release.externalEffects).toBe(false);
    expect(release.applyPolicy.remoteDryRunBeforeApplyRequired).toBe(true);
    expect(release.applyPolicy.edgeFunctionMutationForbidden).toBe(true);
    expect(fs.existsSync(path.join(root, "supabase/migrations", migration))).toBe(true);
    const backend = JSON.parse(
      read("docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json"),
    );
    expect(backend.domains[scope].migrationsPrefix).toEqual(["20261020240000"]);
    expect(backend.domains[scope].edgeFunctions).toEqual([]);
  });

  it("is a migration-only scope in the production workflow", () => {
    const workflow = read(".github/workflows/deploy-production.yml");
    expect(workflow).toContain(`          - ${scope}\n`);
    expect(workflow).toContain(`            ${scope}) ;;`);
    expect(workflow).toContain(`BACKEND_MANIFEST=${manifestPath}`);
    expect(workflow).toContain(`inputs.edge_manifest == '${scope}' && '${scope}'`);
    const guard = workflow.slice(
      workflow.indexOf("Require exact authenticated permissions migration-only release scope"),
    );
    const guardBody = guard.slice(0, guard.indexOf("      - name: ", 10));
    expect(guardBody).toContain('test "${{ inputs.deploy_edge_functions }}" = false');
    expect(guardBody).toContain('test "${{ inputs.deploy_application }}" = false');
    expect(guardBody).toContain('test "${{ inputs.mutate_runtime_environment }}" = false');
  });

  it("only changes grants and the three CRM history wrappers", () => {
    const sql = read(`supabase/migrations/${migration}`)
      .split("\n")
      .filter((line) => !line.trimStart().startsWith("--"))
      .join("\n");
    expect(sql).not.toMatch(/\b(insert\s+into|update\s+\w+\.\w+\s+set|delete\s+from|truncate)\b/i);
    expect(sql).not.toMatch(/\bdrop\s+(table|schema|column|function)\b/i);
    expect(sql).not.toMatch(/grant\s+usage\s+on\s+schema\s+private/i);
    expect(sql).toContain("grant select (empresa_id) on public.agents to authenticated;");
    expect(sql.match(/security definer/g)).toHaveLength(1);
    expect(sql).toContain(
      "alter function public.crm_get_lead_timeline(uuid, integer) security definer;",
    );
  });
});
