import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import test from "node:test";

const root = path.resolve(import.meta.dirname, "../..");
const read = (file) => fs.readFileSync(path.join(root, file), "utf8");
const step = (workflow, name) => {
  const start = workflow.indexOf(`      - name: ${name}`);
  assert.notEqual(start, -1, `workflow step exists: ${name}`);
  const end = workflow.indexOf("\n      - ", start + 1);
  assert.notEqual(end, -1, `workflow step has a following step: ${name}`);
  return workflow.slice(start, end);
};

const scope = "patient_portal_finance_dependents_20261019";
const manifestPath = "docs/eden/specs/eva-patient-portal-finance-dependents-release-20261019.json";

test("patient portal Financeiro and Dependentes release is application only", () => {
  const release = JSON.parse(read(manifestPath));
  const domain = release.domains[scope];
  assert.deepEqual(domain.migrations, []);
  assert.deepEqual(domain.edgeFunctions, []);
  assert.equal(domain.application, true);
  assert.equal(release.externalEffects, false);
  assert.equal(release.productionMutationAuthorized, false);
  assert.equal(release.applyPolicy.terminalSuccessfulMainCertificationRequired, true);
});

test("production workflow requires the exact patient portal Financeiro and Dependentes scope", () => {
  const workflow = read(".github/workflows/deploy-production.yml");
  assert.match(workflow, new RegExp(`- ${scope}`));
  assert.match(workflow, new RegExp(`${scope}\\) ;;`));
  const selection = step(
    workflow,
    "Select isolated patient portal Financeiro and Dependentes manifest",
  );
  assert.match(selection, new RegExp(`if: inputs\\.edge_manifest == '${scope}'`));
  assert.match(selection, new RegExp(manifestPath.replaceAll("/", "\\/")));

  const guard = step(
    workflow,
    "Require exact patient portal Financeiro and Dependentes app release scope",
  );
  assert.match(guard, new RegExp(`if: inputs\\.edge_manifest == '${scope}'`));
  for (const input of [
    "preview_migrations",
    "apply_migrations",
    "deploy_edge_functions",
    "runtime_recreate",
    "mutate_runtime_environment",
    "rotate_scheduler_secret",
    "retire_private_llm",
    "configure_clinic_patient_return",
    "activate_patient_registration",
    "activate_aiqfome_catalog_canary",
  ]) {
    assert.ok(
      guard.includes('test "${{ inputs.' + input + ' }}" = false'),
      `${input} must be false`,
    );
  }
  assert.match(guard, /test "\$\{\{ inputs\.deploy_application \}\}" = true/);

  const certification = step(
    workflow,
    "Require terminal successful main certification for patient portal Financeiro and Dependentes",
  );
  assert.match(certification, /-f head_sha="\$RELEASE_SHA" -f branch=main -f event=push/);
  assert.match(
    certification,
    /\.head_sha == \$sha and \.status == "completed" and \.conclusion == "success"/,
  );
});
