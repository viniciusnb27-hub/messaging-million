import fs from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";

const root = path.resolve(__dirname, "../..");
const read = (file: string) => fs.readFileSync(path.join(root, file), "utf8");

const scope = "eva_clevel_self_confirm_20261023";
const manifestPath = "docs/eden/specs/eva-clevel-self-confirm-release-20261023.json";
const migration = "20261023120000_eva_clevel_self_confirm.sql";

describe("C-Level self-confirm release", () => {
  it("is one migration, without application or Edge Functions", () => {
    const release = JSON.parse(read(manifestPath));
    expect(release.humanAuthorization.scope.migrations).toEqual([migration]);
    expect(release.humanAuthorization.scope.application).toBe(false);
    expect(Object.keys(release.domains)).toEqual([scope]);
    expect(release.domains[scope]).toMatchObject({
      migrationsPrefix: ["20261023120000"],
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
    expect(backend.domains[scope].migrationsPrefix).toEqual(["20261023120000"]);
    expect(backend.domains[scope].edgeFunctions).toEqual([]);
  });

  it("is a migration-only scope in the production workflow", () => {
    const workflow = read(".github/workflows/deploy-production.yml");
    expect(workflow).toContain(`          - ${scope}\n`);
    expect(workflow).toContain(`            ${scope}) ;;`);
    expect(workflow).toContain(`BACKEND_MANIFEST=${manifestPath}`);
    expect(workflow).toContain(`inputs.edge_manifest == '${scope}' && '${scope}'`);
    const guard = workflow.slice(
      workflow.indexOf("Require exact C-Level self-confirm migration-only release scope"),
    );
    const guardBody = guard.slice(0, guard.indexOf("      - name: ", 10));
    expect(guardBody).toContain('test "${{ inputs.deploy_edge_functions }}" = false');
    expect(guardBody).toContain('test "${{ inputs.deploy_application }}" = false');
    expect(guardBody).toContain('test "${{ inputs.mutate_runtime_environment }}" = false');
    const certification = workflow.slice(
      workflow.indexOf("Require terminal successful main certification for C-Level self-confirm"),
    );
    const certificationBody = certification.slice(0, certification.indexOf("      - name: ", 10));
    expect(certificationBody).toContain("select(.head_sha == env.RELEASE_SHA)");
    expect(certificationBody).not.toContain('-f head_sha="$RELEASE_SHA"');
  });

  it("only removes the three self-confirm guards and the Salvy check", () => {
    const sql = read(`supabase/migrations/${migration}`)
      .split("\n")
      .filter((line) => !line.trimStart().startsWith("--"))
      .join("\n");
    expect(sql).not.toMatch(/\b(insert\s+into|update\s+\w+\.\w+\s+set|delete\s+from|truncate)\b/i);
    expect(sql).not.toMatch(/\bdrop\s+(table|schema|column|function)\b/i);
    expect(sql).not.toMatch(/\bgrant\b/i);
    expect(sql).toContain("public.eva_salvy_provision_batch_approve(uuid,text)");
    expect(sql).toContain("public.eva_finance_review_financial_approval(uuid,text,text)");
    expect(sql).toContain("public.eva_finance_weekly_close_validate(uuid,uuid,date,text)");
    expect(sql.match(/drop constraint/g)).toHaveLength(1);
  });
});
