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

const scope = "patient_pa_session_recovery_20261019";
const manifestPath = "docs/eden/specs/eva-patient-pa-session-recovery-release-20261019.json";
const migration = "20261019120000_eva_clinic_emergency_session_stale_recovery.sql";

describe("patient PA session recovery release", () => {
  it("is one migration, one Edge Function and the application", () => {
    const release = JSON.parse(read(manifestPath));
    expect(release.humanAuthorization.scope.migrations).toEqual([migration]);
    expect(release.domains[scope]).toMatchObject({
      migrationsPrefix: ["20261019120000"],
      edgeFunctions: ["eva-clinic-emergency-session"],
      application: true,
    });
    expect(release.productionMutationAuthorized).toBe(false);
    expect(release.applyPolicy.clinicalFinanceSyncActivationNotIncluded).toBe(true);
    expect(fs.existsSync(path.join(root, "supabase/migrations", migration))).toBe(true);
    const substrate = JSON.parse(
      read("docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json"),
    );
    expect(JSON.stringify(substrate)).toContain(`"${scope}"`);
  });

  it("is guarded in the production workflow", () => {
    const workflow = read(".github/workflows/deploy-production.yml");
    expect(workflow).toContain(`- ${scope}`);
    expect(workflow).toContain(`${scope}) ;;`);
    expect(workflow).toContain(`inputs.edge_manifest == '${scope}' && '${scope}'`);
    expect(step(workflow, "Select isolated patient PA session recovery manifest")).toContain(
      manifestPath,
    );
    const guard = step(workflow, "Require exact patient PA session recovery release scope");
    expect(guard).toContain(`if: inputs.edge_manifest == '${scope}'`);
    for (const input of [
      "runtime_recreate",
      "mutate_runtime_environment",
      "rotate_scheduler_secret",
      "retire_private_llm",
      "configure_clinic_patient_return",
      "activate_patient_registration",
      "activate_aiqfome_catalog_canary",
    ])
      expect(guard).toContain('test "${{ inputs.' + input + ' }}" = false');
    const certification = step(
      workflow,
      "Require terminal successful main certification for patient PA session recovery",
    );
    expect(certification).toContain('-f head_sha="$RELEASE_SHA" -f branch=main -f event=push');
  });

  it("patches live function bodies only through asserted fragments", () => {
    const sql = read(`supabase/migrations/${migration}`);
    expect(sql).toContain("emergency_recovery_definition_mismatch");
    expect(sql).toContain("drop function private.eva_emergency_recovery_patch");
    expect(sql).toMatch(
      /grant execute on function public\.eva_clinic_emergency_session_recheck_target\(uuid,uuid,uuid,uuid\) to service_role;/,
    );
    expect(sql).not.toMatch(/recheck_target\([^)]*\) to (anon|authenticated)/);
  });
});
