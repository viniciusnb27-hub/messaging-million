import fs from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";

const root = path.resolve(process.cwd());
const read = (file: string) => fs.readFileSync(path.join(root, file), "utf8");
const scope = "patient_separate_principal_20261011";
const domain = "mobimedical_patient_separate_principal_20261011";
const manifest = "docs/eden/specs/eva-patient-separate-principal-release-20261011.json";
const migrations = [
  "20261011032235_eva_patient_separate_principal_core.sql",
  "20261011032236_eva_patient_separate_principal_scope.sql",
  "20261011232100_eva_patient_auth_pending_bind_cutover.sql",
];
const step = (name: string) => {
  const workflow = read(".github/workflows/deploy-production.yml");
  const start = workflow.indexOf(`      - name: ${name}`);
  expect(start, name).not.toBe(-1);
  const end = workflow.indexOf("\n      - ", start + 1);
  expect(end, name).not.toBe(-1);
  return workflow.slice(start, end);
};

describe("separate patient-principal release scope", () => {
  it("packages only its three migrations without production authorization", () => {
    const release = JSON.parse(read(manifest));
    expect(release.state).toBe("CANDIDATE_REQUIRES_CERTIFICATION");
    expect(release.productionMutationAuthorized).toBe(false);
    expect(release.externalEffects).toBe(false);
    expect(release.humanAuthorization.scope.productionMutationAuthorized).toBe(false);
    expect(release.humanAuthorization.scope.migrations).toEqual(migrations);
    expect(release.humanAuthorization.scope.edgeFunctions).toEqual([]);
    expect(Object.keys(release.domains)).toEqual([domain]);
    expect(release.domains[domain].migrations).toEqual(migrations);
    expect(release.domains[domain].migrationsPrefix).toEqual(
      migrations.map((name) => name.slice(0, 14)),
    );
    expect(release.domains[domain].edgeFunctions).toEqual([]);
    for (const key of [
      "exactMainShaRequired",
      "terminalSuccessfulMainCertificationRequired",
      "remoteDryRunBeforeApplyRequired",
      "includeAllMigrationPushForbidden",
      "edgeFunctionMutationForbidden",
      "providerActivationForbidden",
      "runtimeEnvironmentMutationForbidden",
      "secretsMutationForbidden",
      "externalEffectsForbidden",
      "patientBindingActivationNotIncluded",
      "patientOtpDeliveryNotIncluded",
    ])
      expect(release.applyPolicy[key], key).toBe(true);
  });

  it("allows preview-only or exact migrations-plus-app and forbids other mutations", () => {
    const guard = step(
      "Require exact separate patient principal migration and application release scope",
    );
    expect(guard).toContain(`if: inputs.edge_manifest == '${scope}'`);
    expect(guard).toMatch(
      /preview_migrations.*== true[\s\S]*apply_migrations.*= false[\s\S]*deploy_application.*= false[\s\S]*else[\s\S]*apply_migrations.*= true[\s\S]*deploy_application.*= true[\s\S]*fi/,
    );
    for (const input of [
      "deploy_edge_functions",
      "runtime_recreate",
      "mutate_runtime_environment",
      "rotate_scheduler_secret",
      "retire_private_llm",
      "configure_clinic_patient_return",
      "activate_patient_registration",
      "activate_aiqfome_catalog_canary",
    ])
      expect(guard).toContain(`test "\${{ inputs.${input} }}" = false`);
    expect(step("Select isolated separate patient principal manifest")).toContain(
      `BACKEND_MANIFEST=${manifest}`,
    );
    const cert = step(
      "Require terminal successful main certification for separate patient principal",
    );
    expect(cert).toMatch(/-f head_sha="\$RELEASE_SHA" -f branch=main -f event=push/);
    expect(cert).toMatch(
      /\.head_sha == \$sha and \.status == "completed" and \.conclusion == "success"/,
    );
    const workflow = read(".github/workflows/deploy-production.yml");
    expect(workflow).toContain(`          - ${scope}\n`);
    expect(workflow).toContain(`            ${scope}) ;;\n`);
    expect(step("Reconcile, preview and apply reviewed pending migrations")).toContain(
      `inputs.edge_manifest == '${scope}' && '${scope}'`,
    );
  });

  it("maps reconciliation to exactly these three forward migrations", () => {
    const reconciler = read("scripts/eden/prepare-pr156-ephemeral-migration-reconciliation.mjs");
    expect(reconciler).toMatch(
      /"patient_separate_principal_20261011",\s*\[\s*"mobimedical_patient_separate_principal_20261011",\s*\[\s*"20261011032235",\s*"20261011032236",\s*"20261011232100"\s*\]\s*,\s*\]/s,
    );
    const backend = JSON.parse(
      read("docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json"),
    );
    expect(backend.domains[domain].migrationsPrefix).toEqual([
      "20261011032235",
      "20261011032236",
      "20261011232100",
    ]);
  });
});
