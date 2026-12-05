import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import test from "node:test";

const root = path.resolve(import.meta.dirname, "../..");
const read = (name) => fs.readFileSync(path.join(root, name), "utf8");
const scope = "patient_limited_first_access";
test("limited first-access release admits one migration and one existing Function without activation", () => {
  const manifest = JSON.parse(
    read("docs/eden/specs/eva-patient-limited-first-access-release-20261006.json"),
  );
  const domain = JSON.parse(
    read("docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json"),
  ).domains[scope];
  assert.deepEqual(manifest.humanAuthorization.scope.migrations, [
    "20261007013800_eva_patient_limited_first_access.sql",
  ]);
  assert.deepEqual(manifest.domains[scope].edgeFunctions, ["eva-patient-clinic-handoff"]);
  assert.deepEqual(domain.migrationsPrefix, ["20261007013800"]);
  assert.deepEqual(domain.edgeFunctions, []);
  assert.deepEqual(domain.releasesExistingEdgeFunctions, ["eva-patient-clinic-handoff"]);
  assert.equal(manifest.productionMutationAuthorized, false);
  assert.equal(manifest.externalEffects, false);
  assert.equal(domain.activation, "UNCHANGED");
  assert.equal(manifest.applyPolicy.secretsMutationForbidden, true);
});
test("deployment preserves exact-main CI, explicit publication confirmation and restricted reconciliation", () => {
  const workflow = read(".github/workflows/deploy-production.yml");
  const dispatchInputs = workflow.split("    inputs:")[1].split("\npermissions:")[0];
  assert.ok((dispatchInputs.match(/^      [a-z_]+:$/gm) ?? []).length <= 25);
  const scopeGuard = workflow
    .split("Require exact limited patient first-access release scope")[1]
    .split("- uses: actions/checkout")[0];
  assert.match(scopeGuard, /PUBLISH_PATIENT_LIMITED_FIRST_ACCESS/);
  assert.match(scopeGuard, /inputs\.patient_registration_confirmation/);
  assert.match(scopeGuard, /inputs\.preview_migrations.*== true/);
  assert.match(scopeGuard, /inputs\.apply_migrations.*= false/);
  assert.match(scopeGuard, /inputs\.deploy_application.*= false/);
  assert.match(scopeGuard, /inputs\.deploy_edge_functions.*= false/);
  assert.match(scopeGuard, /inputs\.apply_migrations.*= true/);
  assert.match(scopeGuard, /inputs\.deploy_application.*= true/);
  assert.match(scopeGuard, /inputs\.deploy_edge_functions.*= true/);
  for (const flag of [
    "runtime_recreate",
    "mutate_runtime_environment",
    "rotate_scheduler_secret",
    "retire_private_llm",
    "configure_clinic_patient_return",
    "activate_patient_registration",
    "activate_aiqfome_catalog_canary",
  ])
    assert.ok(scopeGuard.includes(`inputs.${flag} }}\" = false`));
  const shaGate = workflow
    .split("Require the exact validated commit")[1]
    .split("- name: Require successful main certification for Aiqfome")[0];
  assert.match(shaGate, /git fetch --no-tags origin main/);
  assert.match(shaGate, /main_sha="\$\(git rev-parse origin\/main\)"/);
  assert.match(shaGate, /test "\$RELEASE_SHA" = "\$main_sha"/);
  const gate = workflow
    .split("Require terminal successful main certification for limited patient first access")[1]
    .split("- uses: actions/setup-node")[0];
  assert.match(gate, /branch=main/);
  assert.match(
    gate,
    /\.head_sha == \$sha and \.status == "completed" and \.conclusion == "success"/,
  );
  const helper = read("scripts/eden/prepare-pr156-ephemeral-migration-reconciliation.mjs");
  assert.match(
    helper,
    /\["patient_limited_first_access", \["patient_limited_first_access", \["20261007013800"\]\]\]/,
  );
});
