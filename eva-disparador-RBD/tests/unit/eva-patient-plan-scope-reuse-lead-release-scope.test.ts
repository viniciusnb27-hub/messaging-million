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

const scope = "eva_patient_plan_scope_reuse_lead_20261019";
const manifestPath = "docs/eden/specs/eva-patient-plan-scope-reuse-lead-release-20261019.json";
const migration = "20261019230050_eva_patient_plan_scope_reuse_lead.sql";

describe("patient plan scope lead reuse release", () => {
  it("is one migration, without application or Edge Functions", () => {
    const release = JSON.parse(read(manifestPath));
    expect(release.humanAuthorization.scope.migrations).toEqual([migration]);
    expect(release.humanAuthorization.scope.application).toBe(false);
    expect(Object.keys(release.domains)).toEqual([scope]);
    expect(release.domains[scope]).toMatchObject({
      migrationsPrefix: ["20261019230050"],
      migrations: [migration],
      edgeFunctions: [],
      application: false,
    });
    expect(release.productionMutationAuthorized).toBe(false);
    expect(release.externalEffects).toBe(false);
    expect(release.applyPolicy.remoteDryRunBeforeApplyRequired).toBe(true);
    expect(release.applyPolicy.edgeFunctionMutationForbidden).toBe(true);
    expect(fs.existsSync(path.join(root, "supabase/migrations", migration))).toBe(true);
    // Sorts after the latest migration applied in production (230000) and before
    // the 230100+ versions reserved by other release scopes.
    expect(migration > "20261019230000_").toBe(true);
    expect(migration < "20261019230100_").toBe(true);
    const backend = JSON.parse(
      read("docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json"),
    );
    expect(backend.domains[scope].migrationsPrefix).toEqual(["20261019230050"]);
    expect(backend.domains[scope].edgeFunctions).toEqual([]);
  });

  it("is guarded in the production workflow", () => {
    const workflow = read(".github/workflows/deploy-production.yml");
    expect(workflow).toContain(`          - ${scope}\n`);
    expect(workflow).toContain(`            ${scope}) ;;\n`);
    expect(workflow).toContain(`inputs.edge_manifest == '${scope}' && '${scope}'`);
    expect(step(workflow, "Select isolated patient plan scope lead reuse manifest")).toContain(
      `BACKEND_MANIFEST=${manifestPath}`,
    );
    const guard = step(workflow, "Require exact patient plan scope lead reuse release scope");
    expect(guard).toContain(`if: inputs.edge_manifest == '${scope}'`);
    for (const input of [
      "deploy_edge_functions",
      "deploy_application",
      "runtime_recreate",
      "mutate_runtime_environment",
      "rotate_scheduler_secret",
      "retire_private_llm",
      "configure_clinic_patient_return",
      "activate_patient_registration",
      "activate_aiqfome_catalog_canary",
    ])
      expect(guard).toContain(`test "\${{ inputs.${input} }}" = false`);
    const certification = step(
      workflow,
      "Require terminal successful main certification for patient plan scope lead reuse",
    );
    expect(certification).toContain(`if: inputs.edge_manifest == '${scope}'`);
    expect(certification).toContain("patient-plan-scope-reuse-lead-main-certification.json");
    expect(certification).toContain(
      '.head_sha == $sha and .status == "completed" and .conclusion == "success"',
    );
  });

  it("only replaces the plan scope function and reuses a single unbound lead", () => {
    const sql = read(`supabase/migrations/${migration}`)
      .split("\n")
      .filter((line) => !line.trimStart().startsWith("--"))
      .join("\n");
    expect(sql).toContain(
      "eva_patient_scope_patch_20261019('private.eva_patient_plan_scope(uuid,boolean)'",
    );
    expect(sql).toContain("patient_scope_definition_mismatch");
    expect(sql).toContain("patient_scope_security_changed");
    expect(sql).toContain("patient_plan_client_reconciliation_required");
    expect(sql).toContain("'reusedLead',n=1");
    expect(sql).toContain(
      "not exists(select 1 from public.eva_client_auth_links al where al.client_id=cl.id)",
    );
    expect(sql).toContain("r.relationship_type in ('DEPENDENT','BENEFICIARY','GUARDIAN')");
    expect(sql).toContain(
      "drop function private.eva_patient_scope_patch_20261019(regprocedure,text,text);",
    );
    expect(sql).not.toMatch(/\bdelete\s+from\b/i);
    expect(sql).not.toMatch(/\btruncate\b/i);
    expect(sql).not.toMatch(/\bdrop\s+(table|schema|column)\b/i);
    expect(sql).not.toMatch(/\bauth\.users\b/i);
    // Reuse never moves the lead: no pipeline/stage/seller/lifecycle assignment in the update.
    const update = sql.match(/update public\.crm_leads set[\s\S]*?where id=client_id;/)?.[0] ?? "";
    expect(update).not.toBe("");
    for (const column of ["pipeline_id", "stage_id", "assigned_seller_id", "lifecycle_status"])
      expect(update).not.toContain(`${column}=`);
    // Only one function is (re)defined by this migration.
    expect(sql.match(/create (or replace )?function/g)).toHaveLength(1);
  });
});
