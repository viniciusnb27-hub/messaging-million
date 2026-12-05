import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import test from "node:test";

const root = path.resolve(import.meta.dirname, "../..");
const read = (file) => fs.readFileSync(path.join(root, file), "utf8");
const workflowStep = (workflow, name) => {
  const start = workflow.indexOf(`      - name: ${name}`);
  assert.notEqual(start, -1, `workflow step exists: ${name}`);
  const end = workflow.indexOf("\n      - ", start + 1);
  assert.notEqual(end, -1, `workflow step has a following step: ${name}`);
  return workflow.slice(start, end);
};
const scope = "mobimedical_crm_archive_20261008";
const migration = "20261008191500_eva_crm_mobimedical_lead_archive_command.sql";

test("MobiMedical CRM reset is a recoverable, migration-only release", () => {
  const release = JSON.parse(
    read("docs/eden/specs/eva-mobimedical-crm-archive-release-20261008.json"),
  );
  const backend = JSON.parse(
    read("docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json"),
  );
  const domain = release.domains[scope];
  assert.deepEqual(domain.migrations, [migration]);
  assert.deepEqual(domain.migrationsPrefix, [migration.slice(0, 14)]);
  assert.deepEqual(domain.edgeFunctions, []);
  assert.equal(release.humanAuthorization.scope.application, false);
  assert.equal(release.productionMutationAuthorized, false);
  assert.equal(release.externalEffects, false);
  assert.deepEqual(backend.domains[scope].migrationsPrefix, [migration.slice(0, 14)]);
  assert.deepEqual(backend.domains[scope].edgeFunctions, []);
  for (const key of [
    "exactMainShaRequired",
    "terminalSuccessfulMainCertificationRequired",
    "remoteDryRunBeforeApplyRequired",
    "providerActivationForbidden",
    "runtimeEnvironmentMutationForbidden",
    "secretsMutationForbidden",
    "schedulerMutationForbidden",
    "includeAllMigrationPushForbidden",
  ])
    assert.equal(release.applyPolicy[key], true, key);
});

test("production workflow cannot bundle app, edge, runtime, or external changes", () => {
  const workflow = read(".github/workflows/deploy-production.yml");
  assert.match(workflow, /- mobimedical_crm_archive_20261008/);

  const manifestSelection = workflowStep(
    workflow,
    "Select isolated MobiMedical CRM archive manifest",
  );
  assert.match(
    manifestSelection,
    /if: inputs\.edge_manifest == 'mobimedical_crm_archive_20261008'/,
  );
  assert.match(
    manifestSelection,
    /BACKEND_MANIFEST=docs\/eden\/specs\/eva-mobimedical-crm-archive-release-20261008\.json/,
  );

  const guardStart = workflow.indexOf(
    "      - name: Require exact MobiMedical CRM archive migration-only release scope",
  );
  assert.notEqual(guardStart, -1, "archive migration-only guard exists");

  const guardEnd = workflow.indexOf("\n      - ", guardStart + 1);
  assert.notEqual(guardEnd, -1, "archive guard has a following step");

  const guard = workflow.slice(guardStart, guardEnd);
  assert.match(guard, /if: inputs\.edge_manifest == 'mobimedical_crm_archive_20261008'/);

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
  ]) {
    assert.ok(
      guard.includes(`test "\${{ inputs.${input} }}" = false`),
      `${input} must be false for the archive release`,
    );
  }

  assert.match(
    guard,
    /if \[\[ "\$\{\{ inputs\.preview_migrations \}\}" == true \]\]; then\s+test "\$\{\{ inputs\.apply_migrations \}\}" = false\s+else\s+test "\$\{\{ inputs\.apply_migrations \}\}" = true\s+fi/,
  );

  const certification = workflowStep(
    workflow,
    "Require terminal successful main certification for MobiMedical CRM archive",
  );
  assert.match(certification, /if: inputs\.edge_manifest == 'mobimedical_crm_archive_20261008'/);
  assert.match(certification, /\.status == "completed" and \.conclusion == "success"/);
});

test("reconciler allows only the one approved forward migration", () => {
  const script = read("scripts/eden/prepare-pr156-ephemeral-migration-reconciliation.mjs");
  assert.match(
    script,
    /"mobimedical_crm_archive_20261008",\s*\["mobimedical_crm_archive_20261008",\s*\["20261008191500"\]\]/s,
  );
  const migrationSql = read(`supabase/migrations/${migration}`);
  assert.match(migrationSql, /private\.eva_crm_lead_archive_items/);
  assert.match(migrationSql, /eva_crm_mobimedical_archive_catalog_approved/);
  assert.match(migrationSql, /auth\.uid\(\) = p_actor_user_id/);
  assert.match(
    migrationSql,
    /create or replace function private\.eva_crm_mobimedical_lead_archive_for_actor/,
  );
  assert.match(
    migrationSql,
    /create or replace function public\.eva_crm_mobimedical_lead_archive_for_actor[\s\S]*?security definer[\s\S]*?auth\.uid\(\) is distinct from p_actor_user_id/,
  );
  assert.match(
    migrationSql,
    /revoke all on function private\.eva_crm_mobimedical_lead_archive_for_actor\([\s\S]*?from public, anon, authenticated, service_role/,
  );
  assert.match(migrationSql, /humanApprovalMode', 'C_LEVEL_OWNER_INVOCATION'/);
  assert.match(migrationSql, /and lead_row\.conversation_id is null/);
  assert.match(
    migrationSql,
    /create trigger eva_mm_archive_state_guard[\s\S]*?before update of empresa_id, lifecycle_status, conversation_id/,
  );
  assert.match(migrationSql, /crm_lead_archived_conversation_link_denied/);
  assert.match(migrationSql, /crm_lead_archive_restore_command_required/);
  assert.match(migrationSql, /notify pgrst, 'reload schema'/);
  assert.doesNotMatch(migrationSql, /\bdelete\s+from\s+public\.crm_leads\b/i);
  assert.match(migrationSql, /lifecycle_status\s*=\s*'archived'/i);
  const pgTap = read("supabase/tests/database/eva_crm_mobimedical_lead_archive_command.test.sql");
  assert.match(pgTap, /select extensions\.plan\(30\)/);
  assert.match(
    pgTap,
    /service role cannot invoke archive endpoints with an asserted human actor id/,
  );
  assert.match(pgTap, /authenticated patient cannot impersonate the C-Level owner/);
  assert.match(pgTap, /archive handler requires the active high-risk approval catalog contract/);
  assert.match(
    pgTap,
    /archive command records the authenticated C-Level owner invocation as approval/,
  );
  assert.match(pgTap, /archive snapshot rows are not blocked by the late-reference guard/);
  assert.match(pgTap, /eligible MobiMedical lead is recoverably archived/);
  assert.match(pgTap, /active patient-auth linkage remains untouched/);
  assert.match(pgTap, /lead linked to a closed conversation remains outside the archive cohort/);
  assert.match(pgTap, /direct archival cannot bypass the audited command/);
  assert.match(pgTap, /tenant reassignment/);
  assert.match(pgTap, /a conversation cannot be attached after a lead is archived/);
});

test("CI and supplemental proof map include the archive regression evidence", () => {
  assert.match(
    read(".github/workflows/ci.yml"),
    /tests\/unit\/mobimedical-crm-archive-release-scope\.test\.mjs/,
  );
  const map = read("scripts/eden/eva-pr156-supplemental-proof-map.mjs");
  assert.match(map, /eva_crm_mobimedical_lead_archive_command\.test\.sql/);
  assert.match(map, /eligible MobiMedical lead is recoverably archived/);
  assert.match(map, /preview excludes patient-linked and conversation-linked leads/);
  assert.match(map, /a conversation cannot be attached after a lead is archived/);
});
