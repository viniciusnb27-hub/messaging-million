import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";
import { test } from "node:test";

const manifestPath = path.resolve(
  "docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json",
);
const original = JSON.parse(fs.readFileSync(manifestPath, "utf8"));
// Execute the production preflight unchanged apart from its two static imports.
// Override only candidate inputs: no checkout writes and no duplicated validator.
const source = fs
  .readFileSync("scripts/eden/eva-pr156-final-static-preflight.mjs", "utf8")
  .replace(/^import .*;\r?\n/gm, "");
function preflight(manifest, configOverride) {
  return vm.runInNewContext(source, {
    fs: {
      ...fs,
      readFileSync(file, ...args) {
        if (
          configOverride !== undefined &&
          path.resolve(file) === path.resolve("supabase/config.toml")
        ) {
          return configOverride;
        }
        return path.resolve(file) === manifestPath
          ? JSON.stringify(manifest)
          : fs.readFileSync(file, ...args);
      },
    },
    path,
    process: { cwd: () => process.cwd() },
    console: { log() {} },
  });
}

test("complete package passes the real production preflight with effects disabled", () => {
  assert.equal(original.productionBaseline.lastKnownProductionMigration, "20260817144519");
  assert.equal(original.productionMutationAuthorized, false);
  assert.equal(original.externalEffects, false);
  assert.equal(original.applyPolicy.includeAllMigrationPushForbidden, true);
  assert.doesNotThrow(() => preflight(original));
});

for (const [name, expectedVerifyJwt] of [
  ["check-webhook", true],
  ["simulator-mobmedical", true],
  ["simulator-clinic-create", true],
  ["eva-patient-clinic-handoff", false],
]) {
  test(`real preflight rejects config drift for ${name}`, () => {
    const config = fs.readFileSync("supabase/config.toml", "utf8");
    const entry = `[functions.${name}]\nverify_jwt = ${expectedVerifyJwt}`;
    assert.ok(config.includes(entry));
    const changed = config.replace(
      entry,
      `[functions.${name}]\nverify_jwt = ${!expectedVerifyJwt}`,
    );
    assert.throws(() => preflight(original, changed), /NO_GO_PR156_EDGE_CONFIG_PARITY/);
  });
}

for (const prefix of [
  "20260905004108",
  "20260905005132",
  "20260905012408",
  "20260905014126",
  "20260905014218",
  "20260905014522",
  "20260905020841",
  "20260905021928",
  "20260905021949",
  "20260905032903",
  "20260905144808",
  "20260905162219",
  "20260905173125",
  "20260905210000",
  "20260915082704",
  "20260915124111",
  "20260915133043",
  "20260919133822",
  "20260919110510",
  "20260919140508",
  "20260919141352",
  "20260919142125",
  "20260919195500",
  "20260928180813",
]) {
  test(`real preflight rejects omission of ${prefix}`, () => {
    const changed = structuredClone(original);
    let occurrences = 0;
    for (const domain of Object.values(changed.domains)) {
      occurrences += (domain.migrationsPrefix ?? []).filter((p) => p === prefix).length;
      if (domain.migrationsPrefix)
        domain.migrationsPrefix = domain.migrationsPrefix.filter((p) => p !== prefix);
    }
    assert.equal(occurrences, 1);
    assert.throws(() => preflight(changed), /NO_GO_PR156_BACKEND_DELTA_COVERAGE/);
  });
}

test("real preflight rejects duplicate function ownership", () => {
  const changed = structuredClone(original);
  changed.domains.clinic.edgeFunctions.push("check-webhook");
  assert.throws(() => preflight(changed), /NO_GO_PR156_DUPLICATE_PACKAGED_EDGE_FUNCTION/);
});

test("all corrected clinic and dispatch handlers are packaged exactly once", () => {
  const functions = Object.values(original.domains).flatMap((d) => d.edgeFunctions ?? []);
  for (const name of [
    "eva-clinic-appointment",
    "simulator-clinic-create",
    "simulator-mobmedical",
    "check-webhook",
    "evolution-webhook",
    "uazapi-webhook",
    "process-message",
    "blast-processor",
    "email-campaigns",
    "email-delivery-worker",
    "asaas-payment-inbox-worker",
    "eva-patient-account-lookup",
    "eva-patient-first-access-request",
    "eva-patient-clinic-handoff",
    "eva-patient-self-registration-start",
    "eva-patient-self-registration-complete",
  ]) {
    assert.equal(functions.filter((f) => f === name).length, 1, name);
  }
});

test("self-registration stays a non-applied candidate with no activation authority", () => {
  const domain = original.domains.patient_self_registration_20260928;
  assert.ok(domain);
  assert.equal(domain.state, "CANDIDATE_REQUIRES_CERTIFICATION");
  assert.deepEqual(domain.migrationsPrefix, ["20260928180813", "20260930225524", "20261004013427"]);
  assert.equal(domain.activation, "FORBIDDEN_UNTIL_EXACT_RELEASE_AND_CONSENTED_SMOKE_APPROVAL");
  assert.equal(domain.externalEffects, false);
  assert.equal(original.productionMutationAuthorized, false);
  assert.equal(original.status, "PACKAGED_NOT_APPLIED");
});
