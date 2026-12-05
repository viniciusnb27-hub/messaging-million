import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { spawnSync } from "node:child_process";
import test from "node:test";

const root = path.resolve(import.meta.dirname, "../..");
const scope = "patient_plan_checkout_20261007";
const versions = [
  "20261007050310",
  "20261007053601",
  "20261007170603",
  "20261007174626",
  "20261007193327",
  "20261007193930",
  "20261007201959",
];
const migrationFiles = [
  "supabase/migrations/20261007050310_eva_clinic_paid_access_priority.sql",
  "supabase/migrations/20261007053601_eva_patient_plan_checkout_dependents.sql",
  "supabase/migrations/20261007170603_eva_mobimedical_plan_lsx_catalog_v2.sql",
  "supabase/migrations/20261007174626_eva_clinic_trial_207_provisioning.sql",
  "supabase/migrations/20261007193327_eva_patient_monthly_subscription_lifecycle.sql",
  "supabase/migrations/20261007193930_eva_patient_clinical_financial_sync.sql",
  "supabase/migrations/20261007201959_eva_patient_clinical_terminal_receipts.sql",
];
const read = (name) => fs.readFileSync(path.join(root, name), "utf8");
test("canonical rules bind paid plans and keep Degustacao separate", () => {
  const rules = read("docs/eden/specs/eva-final-business-rules-20260818.yaml");
  assert.match(rules, /^  b2c_catalog_version: mobimedical-20261007-v2$/m);
  assert.match(rules, /^  existing_contract_snapshots_preserved: true$/m);
  const plans = rules.split("  b2c_plans:\n")[1]?.split("\n  b2b_offers:")[0];
  assert.ok(plans, "canonical B2C section required");
  assert.deepEqual(
    [...plans.matchAll(/^    (\w+):$/gm)].map((match) => match[1]),
    ["individual", "dual", "family"],
  );
  for (const [code, price, lives, planId] of [
    ["individual", 39.9, 1, 203],
    ["dual", 59.9, 2, 204],
    ["family", 89.9, 3, 206],
  ]) {
    const plan = plans.split(`    ${code}:\n`)[1]?.split(/\n    \w+:/)[0];
    assert.ok(plan, `canonical ${code} required`);
    assert.equal(Number(plan.match(/^      monthly_price_brl: (\d+\.\d+)$/m)?.[1]), price);
    assert.equal(Number(plan.match(/^      covered_people: (\d+)$/m)?.[1]), lives);
    assert.equal(Number(plan.match(/^      lsx_plan_id: (\d+)$/m)?.[1]), planId);
  }
  const trial = rules.split("  trial:\n")[1]?.split(/\n  \w+:/)[0];
  assert.ok(trial, "canonical trial section required");
  assert.match(trial, /^    lsx_plan_id: 207$/m);
  assert.match(trial, /^    pa_consultation_limit: 1$/m);
  assert.match(trial, /^    provider_binding_requires_governed_command_and_receipt: true$/m);
  assert.match(rules, /^  silent_contract_change: false$/m);
});
test("release scope has exactly seven forward migrations and six explicitly authorized Functions", () => {
  const manifest = JSON.parse(
    read("docs/eden/specs/eva-patient-plan-checkout-release-20261007.json"),
  );
  const domain = JSON.parse(
    read("docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json"),
  ).domains[scope];
  const backend = JSON.parse(
    read("docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json"),
  );
  assert.deepEqual(manifest.domains[scope].migrationsPrefix, versions);
  assert.deepEqual(domain.migrationsPrefix, versions);
  assert.equal(
    manifest.humanAuthorization.scope.purpose,
    "UNIFIED_MONTHLY_PATIENT_FINANCIAL_DELIVERY",
  );
  assert.equal(manifest.humanAuthorization.scope.codeOnlyUntilMainCertification, true);
  assert.deepEqual(manifest.domains[scope].edgeFunctions, [
    "eva-patient-plan-checkout",
    "eva-clinic-patient-onboarding",
    "eva-clinic-emergency-session",
    "asaas-webhook",
    "asaas-payment-inbox-worker",
    "eva-finance-mobimedical-plan-offers",
  ]);
  assert.deepEqual(domain.edgeFunctions, ["eva-patient-plan-checkout"]);
  assert.ok(
    backend.domains.mobimedical_sale_access_20260908.edgeFunctions.includes(
      "eva-clinic-patient-onboarding",
    ),
    "onboarding must remain owned by the existing sale-access domain",
  );
  assert.ok(
    backend.domains.clinic.edgeFunctions.includes("eva-clinic-emergency-session"),
    "emergency session must remain owned by its existing clinical domain",
  );
  assert.ok(
    backend.domains.mobimedical_plan_control_20260908.edgeFunctions.includes(
      "eva-finance-mobimedical-plan-offers",
    ),
    "patient catalog approval must preserve the existing administrative plan-control owner",
  );
  assert.ok(
    backend.domains.finance_controls.edgeFunctions.includes("asaas-webhook") &&
      backend.domains.finance_controls.edgeFunctions.includes("asaas-payment-inbox-worker"),
    "Asaas functions must remain owned by the existing finance domain",
  );
  assert.match(manifest.domains[scope].rule, /canonical RECEIVED payment evidence/);
  assert.match(manifest.domains[scope].rule, /does not activate patient access or trials/);
  const packagedFunctions = Object.values(backend.domains).flatMap(
    (entry) => entry.edgeFunctions ?? [],
  );
  assert.equal(
    packagedFunctions.length,
    new Set(packagedFunctions).size,
    "each packaged Edge Function must have exactly one canonical owner",
  );
  assert.equal(manifest.productionMutationAuthorized, false);
  assert.equal(manifest.externalEffects, false);
  for (const key of [
    "pruningRemoteFunctionsForbidden",
    "includeAllMigrationPushForbidden",
    "providerActivationForbidden",
    "secretsMutationForbidden",
    "runtimeEnvironmentMutationForbidden",
    "schedulerMutationForbidden",
  ])
    assert.equal(manifest.applyPolicy[key], true);
  const workflow = read(".github/workflows/deploy-production.yml");
  assert.match(workflow, /Verify existing clinical secret names before the scoped release/);
  assert.match(workflow, /supabase secrets list --project-ref/);
  assert.ok(
    workflow.indexOf("Verify existing clinical secret names before the scoped release") <
      workflow.indexOf("Reconcile, preview and apply reviewed pending migrations"),
  );
  const gate = workflow.split(
    "Require terminal successful main certification for patient plan checkout",
  )[1];
  assert.ok(gate, "explicit main CI gate required");
  assert.match(gate, /head_sha="\$RELEASE_SHA"/);
  assert.match(gate, /branch=main/);
  assert.match(gate, /event=push/);
  assert.match(
    gate,
    /\.head_sha == \$sha and \.status == "completed" and \.conclusion == "success"/,
  );
});

test("actual reconciler prepares only the exact scoped candidates", () => {
  const temp = fs.mkdtempSync(path.join(os.tmpdir(), "eva-patient-plan-scope-"));
  const index = path.join(temp, "index");
  const env = { ...process.env, GIT_INDEX_FILE: index };
  const git = (...args) => {
    const result = spawnSync("git", args, { cwd: root, encoding: "utf8", env });
    assert.equal(result.status, 0, result.stderr);
    return result.stdout.trim();
  };
  try {
    git("read-tree", "HEAD");
    git(
      "add",
      "docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json",
      ...migrationFiles,
    );
    const tree = git("write-tree");
    const source = git(
      "-c",
      "user.name=Patient scope fixture",
      "-c",
      "user.email=patient-scope@example.invalid",
      "commit-tree",
      tree,
      "-p",
      "HEAD",
      "-m",
      "synthetic scoped reconciliation fixture",
    );
    const workspace = path.join(temp, "workspace");
    const result = spawnSync(
      process.execPath,
      [
        "scripts/eden/prepare-pr156-ephemeral-migration-reconciliation.mjs",
        "prepare",
        "--workspace",
        workspace,
      ],
      {
        cwd: root,
        encoding: "utf8",
        env: {
          ...process.env,
          EVA_PR156_RECONCILE_SOURCE_REF: source,
          EVA_PR156_RECONCILE_DOMAIN_SCOPE: scope,
        },
      },
    );
    assert.equal(result.status, 0, result.stderr);
    const marker = JSON.parse(
      fs.readFileSync(path.join(workspace, ".eva-pr156-ephemeral-reconciliation.json"), "utf8"),
    );
    assert.equal(marker.domainScope, scope);
    assert.deepEqual(
      marker.candidates.map((item) => item.version),
      versions,
    );
    assert.deepEqual(
      marker.candidates.map((item) => item.file),
      migrationFiles,
    );
  } finally {
    fs.rmSync(temp, { recursive: true, force: true });
  }
});
