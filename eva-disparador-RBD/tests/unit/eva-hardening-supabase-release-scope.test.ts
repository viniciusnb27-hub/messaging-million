// @vitest-environment node
import { describe, expect, it } from "vitest";
import { spawnSync } from "node:child_process";
import { readFileSync } from "node:fs";

const manifestPath = "docs/eden/specs/eva-hardening-supabase-release-20261020.json";
const packagePath = "docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json";
const workflow = readFileSync(".github/workflows/deploy-production.yml", "utf8");
const scope = "eva_hardening_supabase_20261020";
const prefixes = ["20261020100000", "20261020100100", "20261020100200"];
const migrations = [
  "20261020100000_eva_hardening_grants.sql",
  "20261020100100_eva_hardening_rls_initplan.sql",
  "20261020100200_eva_hardening_medium_findings.sql",
];
const alwaysFalse = [
  "deploy_application",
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
  const guard = step("Require exact EVA Supabase hardening migration-only release scope");
  const script = guard
    .split("        run: |\n")[1]
    .split("\n")
    .map((line) => line.replace(/^ {10}/, ""))
    .join("\n")
    .replace(/\$\{\{ inputs\.([a-z_]+) \}\}/g, (_match, name) => values[name] ?? "false");
  return spawnSync("bash", ["-c", script], { encoding: "utf8", timeout: 5000 });
}

describe("EVA Supabase hardening release", () => {
  it("ships the three hardening migrations only, never the application or an Edge Function", () => {
    const manifest = JSON.parse(readFileSync(manifestPath, "utf8"));
    expect(Object.keys(manifest.domains)).toEqual([scope]);
    expect(manifest.domains[scope]).toMatchObject({
      migrationsPrefix: prefixes,
      migrations,
      edgeFunctions: [],
      application: false,
    });
    expect(manifest.humanAuthorization.scope.migrations).toEqual(migrations);
    expect(manifest.externalEffects).toBe(false);
    expect(manifest.productionMutationAuthorized).toBe(false);
    expect(manifest.applyPolicy.remoteDryRunBeforeApplyRequired).toBe(true);
    expect(manifest.applyPolicy.applicationDeployForbidden).toBe(true);
    for (const file of migrations) {
      expect(readFileSync(`supabase/migrations/${file}`, "utf8")).toContain("begin;");
    }
    expect(workflow).toContain(`          - ${scope}\n`);
    expect(workflow).toContain(`            ${scope}) ;;\n`);
    expect(workflow).toContain(`inputs.edge_manifest == '${scope}' && '${scope}'`);
    expect(step("Select isolated EVA Supabase hardening manifest")).toContain(
      `BACKEND_MANIFEST=${manifestPath}`,
    );
  });

  it("packages the migrations once, without Edge Functions", () => {
    const backend = JSON.parse(readFileSync(packagePath, "utf8"));
    expect(backend.domains[scope].migrationsPrefix).toEqual(prefixes);
    expect(backend.domains[scope].edgeFunctions).toEqual([]);
  });

  it("allows only a preview run or the exact migration-only apply run", () => {
    const base = Object.fromEntries(alwaysFalse.map((name) => [name, "false"]));
    const preview = { ...base, preview_migrations: "true", apply_migrations: "false" };
    const apply = { ...base, preview_migrations: "false", apply_migrations: "true" };
    expect(runGuard(preview).status).toBe(0);
    expect(runGuard(apply).status).toBe(0);
    expect(runGuard({ ...apply, apply_migrations: "false" }).status).not.toBe(0);
    expect(runGuard({ ...preview, apply_migrations: "true" }).status).not.toBe(0);
    for (const flag of alwaysFalse) {
      expect(runGuard({ ...apply, [flag]: "true" }).status).not.toBe(0);
      expect(runGuard({ ...preview, [flag]: "true" }).status).not.toBe(0);
    }
  }, 30_000);

  it("requires completed successful main CI for the exact release SHA", () => {
    const certification = step(
      "Require terminal successful main certification for EVA Supabase hardening",
    );
    expect(certification).toContain(`if: inputs.edge_manifest == '${scope}'`);
    expect(certification).toContain('-f head_sha="$RELEASE_SHA" -f branch=main -f event=push');
    expect(certification).toContain(
      '.head_sha == $sha and .status == "completed" and .conclusion == "success"',
    );
  });
});
