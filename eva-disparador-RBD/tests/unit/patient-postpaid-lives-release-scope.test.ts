// @vitest-environment node
import { describe, expect, it } from "vitest";
import { spawnSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { skipWithoutBash } from "../host-capabilities";

const manifestPath = "docs/eden/specs/eva-patient-postpaid-lives-release-20261019.json";
const packagePath = "docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json";
const workflow = readFileSync(".github/workflows/deploy-production.yml", "utf8");
const scope = "patient_postpaid_lives_20261019";
const migrations = ["20261019170000_eva_finance_postpaid_lives_clinical_access.sql"];
const alwaysFalse = [
  "deploy_edge_functions",
  "runtime_recreate",
  "mutate_runtime_environment",
  "rotate_scheduler_secret",
  "retire_private_llm",
  "configure_clinic_patient_return",
  "activate_patient_registration",
  "activate_aiqfome_catalog_canary",
];

function step(name: string) {
  const body = workflow.split(`      - name: ${name}\n`)[1];
  expect(body).toBeDefined();
  return body.split(/\n {6}- (?:name|uses):/)[0];
}

function runGuard(values: Record<string, string>) {
  const guard = step("Require exact patient post-paid lives clinical access release scope");
  const script = guard
    .split("        run: |\n")[1]
    .split("\n")
    .map((line) => line.replace(/^ {10}/, ""))
    .join("\n")
    .replace(/\$\{\{ inputs\.([a-z_]+) \}\}/g, (_match, name) => values[name] ?? "false");
  return spawnSync("bash", ["-c", script], { encoding: "utf8", timeout: 5000 });
}

describe("patient post-paid lives clinical access release", () => {
  it("ships one migration plus the application, never an Edge Function", () => {
    const manifest = JSON.parse(readFileSync(manifestPath, "utf8"));
    expect(Object.keys(manifest.domains)).toEqual([scope]);
    expect(manifest.domains[scope]).toMatchObject({
      migrationsPrefix: ["20261019170000"],
      migrations,
      edgeFunctions: [],
      application: true,
    });
    expect(manifest.humanAuthorization.scope.migrations).toEqual(migrations);
    expect(manifest.externalEffects).toBe(false);
    expect(manifest.productionMutationAuthorized).toBe(false);
    expect(manifest.applyPolicy.remoteDryRunBeforeApplyRequired).toBe(true);
    expect(manifest.applyPolicy.providerActivationForbidden).toBe(true);
    expect(manifest.applyPolicy.requiresAppliedReleases).toEqual([
      "patient_contract_terms_20261019",
    ]);
    expect(workflow).toContain(`          - ${scope}\n`);
    expect(workflow).toContain(`            ${scope}) ;;\n`);
    expect(workflow).toContain(`inputs.edge_manifest == '${scope}' && '${scope}'`);
    expect(step("Select isolated patient post-paid lives clinical access manifest")).toContain(
      `BACKEND_MANIFEST=${manifestPath}`,
    );
  });

  it("packages the migration once, without Edge Functions", () => {
    const backend = JSON.parse(readFileSync(packagePath, "utf8"));
    expect(backend.domains[scope].migrationsPrefix).toEqual(["20261019170000"]);
    expect(backend.domains[scope].edgeFunctions).toEqual([]);
  });

  it("allows only a preview run or the exact apply + application run", ({ skip }) => {
    skip(skipWithoutBash());
    const base = Object.fromEntries(alwaysFalse.map((name) => [name, "false"]));
    const preview = {
      ...base,
      preview_migrations: "true",
      apply_migrations: "false",
      deploy_application: "false",
    };
    const apply = {
      ...base,
      preview_migrations: "false",
      apply_migrations: "true",
      deploy_application: "true",
    };
    expect(runGuard(preview).status).toBe(0);
    expect(runGuard(apply).status).toBe(0);
    expect(runGuard({ ...apply, deploy_application: "false" }).status).not.toBe(0);
    expect(runGuard({ ...apply, apply_migrations: "false" }).status).not.toBe(0);
    expect(runGuard({ ...preview, deploy_application: "true" }).status).not.toBe(0);
    for (const flag of alwaysFalse) {
      expect(runGuard({ ...apply, [flag]: "true" }).status).not.toBe(0);
    }
  }, 30_000);

  it("requires completed successful main CI for the exact release SHA", () => {
    const certification = step(
      "Require terminal successful main certification for patient post-paid lives clinical access",
    );
    expect(certification).toContain(`if: inputs.edge_manifest == '${scope}'`);
    expect(certification).toContain('-f head_sha="$RELEASE_SHA" -f branch=main -f event=push');
    expect(certification).toContain(
      '.head_sha == $sha and .status == "completed" and .conclusion == "success"',
    );
  });
});
