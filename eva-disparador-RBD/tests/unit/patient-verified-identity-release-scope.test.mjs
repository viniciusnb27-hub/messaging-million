import assert from "node:assert/strict";
import crypto from "node:crypto";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";

const root = path.resolve(import.meta.dirname, "../..");
const helper = path.join(root, "scripts/eden/prepare-pr156-ephemeral-migration-reconciliation.mjs");
const packagePath = "docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json";
const migrationPath = "supabase/migrations/20261005152216_eva_patient_verified_identity.sql";
const manifestPath = "docs/eden/specs/eva-patient-verified-identity-release-20261005.json";
const scope = "patient_verified_identity";
const migrationVersion = "20261005152216";

function runGit(args, env = {}) {
  return spawnSync("git", args, {
    cwd: root,
    encoding: "utf8",
    env: { ...process.env, ...env },
  });
}

function scopedSourceRef() {
  const index = path.join(
    os.tmpdir(),
    `eva-patient-verified-identity-index-${crypto.randomUUID()}`,
  );
  const env = { GIT_INDEX_FILE: index };
  const run = (args) => {
    const result = runGit(args, env);
    assert.equal(result.status, 0, result.stderr);
    return result.stdout.trim();
  };
  try {
    run(["read-tree", "HEAD"]);
    const added = runGit(["add", packagePath, migrationPath], env);
    assert.equal(added.status, 0, added.stderr);
    const tree = run(["write-tree"]);
    return run([
      "-c",
      "user.name=Verified identity scope test",
      "-c",
      "user.email=verified-identity-scope-test@example.invalid",
      "commit-tree",
      tree,
      "-p",
      "HEAD",
      "-m",
      "temporary patient verified identity scope fixture",
    ]);
  } finally {
    fs.rmSync(index, { force: true });
  }
}

function invoke(sourceRef, domainScope, ...args) {
  return spawnSync(process.execPath, [helper, ...args], {
    cwd: root,
    encoding: "utf8",
    env: {
      ...process.env,
      EVA_PR156_RECONCILE_SOURCE_REF: sourceRef,
      EVA_PR156_RECONCILE_DOMAIN_SCOPE: domainScope,
    },
  });
}

function createFetchedInventory(workspace, marker) {
  const audited = JSON.parse(
    fs.readFileSync(
      path.join(root, "docs/eden/evidence/PR156-REMOTE-15-STATEMENTS-AUDITED-EXPORT-20260820.json"),
      "utf8",
    ),
  );
  const migrationDir = path.join(workspace, "remote-fetch", "supabase", "migrations");
  for (const version of marker.expectedRemoteVersions) {
    const historical = marker.expectedHistorical15.find((entry) => entry.version === version);
    const suffix = historical?.name || `remote_history_${version}`;
    const content = historical
      ? `${audited.rows.find((entry) => entry.version === version).statements.join(";\n")};\n`
      : `-- remote ${version}\nselect 1;\n`;
    fs.writeFileSync(path.join(migrationDir, `${version}_${suffix}.sql`), content);
  }
}

function scopeWorkflowBlocks(workflow) {
  return [
    ...workflow.matchAll(
      /      - name: [^\n]+\n        if: inputs\.edge_manifest == 'patient_verified_identity'[^\n]*\n([\s\S]*?)(?=\n      - )/g,
    ),
  ].map((match) => match[1]);
}

function assertWorkflowInputValue(guard, input, value) {
  assert.match(guard, new RegExp(`test "\\$\\{\\{ inputs\\.${input} \\}\\}" = ${value}`));
}

test("patient verified identity release admits only preview-only or migration-plus-app profiles", () => {
  const manifest = JSON.parse(fs.readFileSync(path.join(root, manifestPath), "utf8"));
  const backend = JSON.parse(fs.readFileSync(path.join(root, packagePath), "utf8"));
  const releaseDomain = manifest.domains[scope];
  const backendDomain = backend.domains[scope];

  assert.equal(manifest.state, "CANDIDATE_REQUIRES_CERTIFICATION");
  assert.deepEqual(manifest.humanAuthorization.scope.migrations, [path.basename(migrationPath)]);
  assert.deepEqual(manifest.humanAuthorization.scope.edgeFunctions, []);
  assert.equal(manifest.humanAuthorization.scope.application, true);
  assert.deepEqual(releaseDomain.edgeFunctions, []);
  assert.deepEqual(backendDomain.migrationsPrefix, [migrationVersion]);
  assert.deepEqual(backendDomain.edgeFunctions, []);
  assert.equal(manifest.productionMutationAuthorized, false);
  assert.equal(manifest.externalEffects, false);

  const workflow = fs.readFileSync(
    path.join(root, ".github/workflows/deploy-production.yml"),
    "utf8",
  );
  assert.match(workflow, /- patient_verified_identity/);
  assert.match(workflow, /EVA_PR156_RECONCILE_DOMAIN_SCOPE:.*patient_verified_identity/);
  assert.match(workflow, /BACKEND_MANIFEST=.*eva-patient-verified-identity-release-20261005\.json/);
  assert.match(
    workflow,
    /Require terminal successful main certification for verified patient identity/,
  );

  const guard = scopeWorkflowBlocks(workflow)
    .filter((block) => /inputs\.apply_migrations/.test(block))
    .join("\n");
  assert.ok(guard, "missing scope-specific release guard");
  // Both exact operating profiles must be represented; there is deliberately
  // no functions-only, preview-plus-apply, or environment/activation profile.
  assert.match(
    guard,
    /if \[\[ "\$\{\{ inputs\.preview_migrations \}\}" == true \]\]; then\s+test "\$\{\{ inputs\.apply_migrations \}\}" = false\s+test "\$\{\{ inputs\.deploy_application \}\}" = false\s+else\s+test "\$\{\{ inputs\.apply_migrations \}\}" = true\s+test "\$\{\{ inputs\.deploy_application \}\}" = true\s+fi/,
  );
  assertWorkflowInputValue(guard, "deploy_edge_functions", "false");
  for (const input of [
    "runtime_recreate",
    "mutate_runtime_environment",
    "rotate_scheduler_secret",
    "retire_private_llm",
    "configure_clinic_patient_return",
    "activate_aiqfome_catalog_canary",
    "activate_patient_registration",
  ]) {
    assertWorkflowInputValue(guard, input, "false");
  }
});

test("patient verified identity reconciliation admits exactly one candidate and rejects a broadened dry-run", () => {
  const temporary = fs.mkdtempSync(
    path.join(os.tmpdir(), "eva-patient-verified-identity-reconcile-"),
  );
  const workspace = path.join(temporary, "workspace");
  const sourceRef = scopedSourceRef();
  try {
    const prepared = invoke(sourceRef, scope, "prepare", "--workspace", workspace);
    assert.equal(prepared.status, 0, prepared.stderr);
    const marker = JSON.parse(
      fs.readFileSync(path.join(workspace, ".eva-pr156-ephemeral-reconciliation.json"), "utf8"),
    );
    assert.equal(marker.domainScope, scope);
    assert.deepEqual(
      marker.candidates.map((candidate) => [candidate.domain, candidate.version]),
      [[scope, migrationVersion]],
    );
    assert.deepEqual(
      marker.pendingCandidates.map((candidate) => candidate.version),
      [migrationVersion],
    );
    createFetchedInventory(workspace, marker);

    const composed = invoke(sourceRef, scope, "compose", "--workspace", workspace);
    assert.equal(composed.status, 0, composed.stderr);
    const composedManifest = JSON.parse(
      fs.readFileSync(path.join(workspace, "reconciled", "COMPOSED-MANIFEST.json"), "utf8"),
    );
    assert.equal(composedManifest.domainScope, scope);
    assert.equal(composedManifest.totalPr156CandidateCount, 1);
    assert.deepEqual(composedManifest.pendingCandidateVersions, [migrationVersion]);

    const dryRun = path.join(temporary, "dry-run.log");
    fs.writeFileSync(dryRun, `Would apply migration ${migrationVersion}\n`);
    const accepted = invoke(
      sourceRef,
      scope,
      "verify-dry-run",
      "--workspace",
      workspace,
      "--output",
      dryRun,
    );
    assert.equal(accepted.status, 0, accepted.stderr);

    fs.appendFileSync(dryRun, "Would apply migration 20261005152217\n");
    const rejected = invoke(
      sourceRef,
      scope,
      "verify-dry-run",
      "--workspace",
      workspace,
      "--output",
      dryRun,
    );
    assert.equal(rejected.status, 2);
    assert.match(rejected.stderr, /NO_GO_PR156_RECONCILE_DRY_RUN_PENDING_SET_MISMATCH/);
  } finally {
    fs.rmSync(temporary, { recursive: true, force: true });
  }
});
