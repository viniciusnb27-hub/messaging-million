import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import test from "node:test";

const root = path.resolve(import.meta.dirname, "../..");
const read = (file) => fs.readFileSync(path.join(root, file), "utf8");
const scope = "mobimedical_auth_reconcile_20261009";
const manifest = "docs/eden/specs/eva-mobimedical-auth-reconcile-release-20261009.json";
const migrations = [
  "20261009032153_eva_clinic_auth_reconcile.sql",
  "20261012000100_eva_clinic_auth_reconcile_private_wrapper_fix.sql",
];
const step = (name) => {
  const workflow = read(".github/workflows/deploy-production.yml");
  const start = workflow.indexOf(`      - name: ${name}`);
  assert.notEqual(start, -1, name);
  const end = workflow.indexOf("\n      - ", start + 1);
  assert.notEqual(end, -1, name);
  return workflow.slice(start, end);
};

test("Auth reconciliation candidate packages one migration and app without effects", () => {
  const release = JSON.parse(read(manifest));
  assert.equal(release.state, "CANDIDATE_REQUIRES_CERTIFICATION");
  assert.equal(release.productionMutationAuthorized, false);
  assert.equal(release.externalEffects, false);
  assert.equal(release.humanAuthorization.scope.productionMutationAuthorized, false);
  assert.equal(release.humanAuthorization.scope.application, true);
  assert.deepEqual(release.humanAuthorization.scope.migrations, migrations);
  assert.deepEqual(release.humanAuthorization.scope.edgeFunctions, []);
  assert.deepEqual(Object.keys(release.domains), [scope]);
  assert.deepEqual(release.domains[scope].migrations, migrations);
  assert.deepEqual(release.domains[scope].migrationsPrefix, ["20261009032153", "20261012000100"]);
  assert.deepEqual(release.domains[scope].edgeFunctions, []);
  assert.equal(release.domains[scope].application, true);
  assert.match(release.domains[scope].rule, /eva_client_payment_snapshot/);
  assert.match(release.domains[scope].rule, /no finance writes or backend changes/);
  for (const key of [
    "exactMainShaRequired",
    "terminalSuccessfulMainCertificationRequired",
    "remoteDryRunBeforeApplyRequired",
    "pruningRemoteFunctionsForbidden",
    "schedulerMutationForbidden",
    "includeAllMigrationPushForbidden",
    "edgeInventoryValidationRequired",
    "edgeFunctionMutationForbidden",
    "providerActivationForbidden",
    "runtimeEnvironmentMutationForbidden",
    "secretsMutationForbidden",
    "billingMutationForbidden",
    "externalEffectsForbidden",
    "accountReconciliationForbidden",
    "patientLinkCommandExecutionNotIncluded",
  ])
    assert.equal(release.applyPolicy[key], true, key);
  const backend = JSON.parse(
    read("docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json"),
  );
  assert.deepEqual(backend.domains[scope].migrationsPrefix, ["20261009032153", "20261012000100"]);
  assert.deepEqual(backend.domains[scope].edgeFunctions, []);
});

test("workflow permits dry-run only or exact migration-plus-app without extra capabilities", () => {
  const guard = step(
    "Require exact MobiMedical Auth reconciliation migration and UI release scope",
  );
  assert.ok(guard.includes(`if: inputs.edge_manifest == '${scope}'`));
  assert.match(
    guard,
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
    assert.ok(guard.includes(`test "\${{ inputs.${input} }}" = false`), input);
  assert.ok(
    step("Select isolated MobiMedical Auth reconciliation manifest").includes(
      `BACKEND_MANIFEST=${manifest}`,
    ),
  );
  const cert = step(
    "Require terminal successful main certification for MobiMedical Auth reconciliation",
  );
  assert.ok(cert.includes(`if: inputs.edge_manifest == '${scope}'`));
  assert.match(cert, /-f head_sha="\$RELEASE_SHA" -f branch=main -f event=push/);
  assert.match(
    cert,
    /\.head_sha == \$sha and \.status == "completed" and \.conclusion == "success"/,
  );
  const workflow = read(".github/workflows/deploy-production.yml");
  assert.ok(workflow.includes(`          - ${scope}\n`));
  assert.ok(workflow.includes(`            ${scope}) ;;\n`));
  assert.ok(
    step("Reconcile, preview and apply reviewed pending migrations").includes(
      `inputs.edge_manifest == '${scope}' && '${scope}'`,
    ),
  );
});

test("reconciler fixes the approved domain to one exact forward migration", () => {
  assert.match(
    read("scripts/eden/prepare-pr156-ephemeral-migration-reconciliation.mjs"),
    /"mobimedical_auth_reconcile_20261009",\s*\["mobimedical_auth_reconcile_20261009",\s*\["20261009032153",\s*"20261012000100"\]\]/s,
  );
  assert.match(
    read("scripts/eden/prepare-pr156-ephemeral-migration-reconciliation.mjs"),
    /NO_GO_PR156_RECONCILE_DOMAIN_SCOPE_CANDIDATE_MISMATCH/,
  );
});

test("forward wrapper fix preserves private-schema isolation", () => {
  const migration = read(
    "supabase/migrations/20261012000100_eva_clinic_auth_reconcile_private_wrapper_fix.sql",
  );
  assert.equal((migration.match(/security definer/g) ?? []).length, 2);
  assert.equal((migration.match(/set search_path = ''/g) ?? []).length, 2);
  assert.match(
    migration,
    /revoke all on function private\.eva_clinic_auth_reconcile_snapshot[\s\S]*from public, anon, authenticated, service_role/,
  );
  assert.match(
    migration,
    /revoke all on function private\.eva_clinic_auth_reconcile_confirm[\s\S]*from public, anon, authenticated, service_role/,
  );
  assert.doesNotMatch(migration, /grant usage on schema private/i);
});
