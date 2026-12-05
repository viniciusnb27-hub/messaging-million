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

const scope = "patient_registration_cpf_in_use_20261019";
const manifestPath = "docs/eden/specs/eva-patient-registration-cpf-in-use-release-20261019.json";
const migration = "20261019180000_eva_patient_registration_cpf_in_use.sql";

describe("patient registration CPF-in-use release", () => {
  it("is one migration, the completion Edge Function and the application", () => {
    const release = JSON.parse(read(manifestPath));
    expect(release.humanAuthorization.scope.migrations).toEqual([migration]);
    expect(release.domains[scope]).toMatchObject({
      migrationsPrefix: ["20261019180000"],
      edgeFunctions: ["eva-patient-self-registration-complete"],
      application: true,
    });
    expect(release.productionMutationAuthorized).toBe(false);
    expect(release.applyPolicy.dataRepairNotIncluded).toBe(true);
    expect(fs.existsSync(path.join(root, "supabase/migrations", migration))).toBe(true);
    // Production refuses a migration older than its latest one.
    for (const file of fs.readdirSync(path.join(root, "supabase/migrations")))
      if (file.startsWith("20261019") && file !== migration && file < "20261019180000")
        expect(file < migration).toBe(true);
    expect(read("docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json")).toContain(
      `"${scope}"`,
    );
  });

  it("is guarded in the production workflow", () => {
    const workflow = read(".github/workflows/deploy-production.yml");
    expect(workflow).toContain(`- ${scope}`);
    expect(workflow).toContain(`${scope}) ;;`);
    expect(workflow).toContain(`inputs.edge_manifest == '${scope}' && '${scope}'`);
    expect(step(workflow, "Select isolated patient registration CPF-in-use manifest")).toContain(
      manifestPath,
    );
    const guard = step(workflow, "Require exact patient registration CPF-in-use release scope");
    expect(guard).toContain(`if: inputs.edge_manifest == '${scope}'`);
    expect(guard).toContain('test "${{ inputs.deploy_edge_functions }}" = true');
    for (const input of [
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
      "Require terminal successful main certification for patient registration CPF-in-use",
    );
    expect(certification).toContain('-f head_sha="$RELEASE_SHA" -f branch=main -f event=push');
    expect(certification).toContain("patient-registration-cpf-in-use-main-certification.json");
  });

  it("answers CPF_IN_USE only from registration_complete and keeps the grants", () => {
    const sql = read(`supabase/migrations/${migration}`);
    expect(sql).toContain("if p_action is distinct from 'registration_complete' then");
    expect(sql).toContain(
      "if sqlerrm is distinct from 'patient_registration_binding_failed' then raise; end if;",
    );
    expect(sql).toMatch(
      /grant execute on function private\.eva_patient_auth_command\(text,jsonb\) to service_role;/,
    );
    expect(sql).not.toMatch(/eva_patient_auth_command\(text,jsonb\) to (anon|authenticated)/);
  });
});
