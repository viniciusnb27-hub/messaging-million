// @vitest-environment node
import { describe, expect, it } from "vitest";
import { spawnSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { skipWithoutBash } from "../host-capabilities";

const manifestPath = "docs/eden/specs/eva-limpeza-dados-teste-release-20261019.json";
const packagePath = "docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json";
const migrationPath = "supabase/migrations/20261019220000_eva_limpar_dados_teste_20261019.sql";
const workflow = readFileSync(".github/workflows/deploy-production.yml", "utf8");
const scope = "eva_limpeza_dados_teste_20261019";
const migrations = ["20261019220000_eva_limpar_dados_teste_20261019.sql"];
const alwaysFalse = [
  "deploy_edge_functions",
  "deploy_application",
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
  const guard = step("Require exact test data cleanup migration-only release scope");
  const script = guard
    .split("        run: |\n")[1]
    .split("\n")
    .map((line) => line.replace(/^ {10}/, ""))
    .join("\n")
    .replace(/\$\{\{ inputs\.([a-z_]+) \}\}/g, (_match, name) => values[name] ?? "false");
  return spawnSync("bash", ["-c", script], { encoding: "utf8", timeout: 5000 });
}

describe("test data cleanup release", () => {
  it("ships one migration, no application and no Edge Function", () => {
    const manifest = JSON.parse(readFileSync(manifestPath, "utf8"));
    expect(Object.keys(manifest.domains)).toEqual([scope]);
    expect(manifest.domains[scope]).toMatchObject({
      migrationsPrefix: ["20261019220000"],
      migrations,
      edgeFunctions: [],
      application: false,
    });
    expect(manifest.humanAuthorization.scope.migrations).toEqual(migrations);
    expect(manifest.externalEffects).toBe(false);
    expect(manifest.productionMutationAuthorized).toBe(false);
    expect(manifest.applyPolicy.remoteDryRunBeforeApplyRequired).toBe(true);
    expect(manifest.applyPolicy.providerActivationForbidden).toBe(true);
    expect(workflow).toContain(`          - ${scope}\n`);
    expect(workflow).toContain(`            ${scope}) ;;\n`);
    expect(workflow).toContain(`inputs.edge_manifest == '${scope}' && '${scope}'`);
    expect(step("Select isolated test data cleanup manifest")).toContain(
      `BACKEND_MANIFEST=${manifestPath}`,
    );
  });

  it("packages the migration once, without Edge Functions", () => {
    const backend = JSON.parse(readFileSync(packagePath, "utf8"));
    expect(backend.domains[scope].migrationsPrefix).toEqual(["20261019220000"]);
    expect(backend.domains[scope].edgeFunctions).toEqual([]);
  });

  it("allows only a migration preview run or the exact migration apply run", ({ skip }) => {
    skip(skipWithoutBash());
    const base = Object.fromEntries(alwaysFalse.map((name) => [name, "false"]));
    const preview = { ...base, preview_migrations: "true", apply_migrations: "false" };
    const apply = { ...base, preview_migrations: "false", apply_migrations: "true" };
    expect(runGuard(preview).status).toBe(0);
    expect(runGuard(apply).status).toBe(0);
    expect(runGuard({ ...preview, apply_migrations: "true" }).status).not.toBe(0);
    expect(
      runGuard({ ...base, preview_migrations: "false", apply_migrations: "false" }).status,
    ).not.toBe(0);
    for (const flag of alwaysFalse) {
      expect(runGuard({ ...apply, [flag]: "true" }).status).not.toBe(0);
    }
  }, 30_000);

  it("requires completed successful main CI for the exact release SHA", () => {
    const certification = step(
      "Require terminal successful main certification for test data cleanup",
    );
    expect(certification).toContain(`if: inputs.edge_manifest == '${scope}'`);
    expect(certification).toContain('-f head_sha="$RELEASE_SHA" -f branch=main -f event=push');
    expect(certification).toContain(
      '.head_sha == $sha and .status == "completed" and .conclusion == "success"',
    );
  });

  it("only archives or cancels: the migration never deletes or touches protected data", () => {
    const sql = readFileSync(migrationPath, "utf8")
      .split("\n")
      .filter((line) => !line.trimStart().startsWith("--"))
      .join("\n");
    expect(sql).not.toMatch(/\bdelete\s+from\b/i);
    expect(sql).not.toMatch(/\btruncate\b/i);
    expect(sql).not.toMatch(/\bdrop\s+(table|schema|column)\b/i);
    expect(sql).not.toMatch(/\bauth\.users\b/i);
    // Every target is an explicit id with an expected name.
    const ids = sql.match(/"id": "[0-9a-f-]{36}"/g) ?? [];
    expect(ids).toHaveLength(10);
    expect(sql).toContain("PARE:");
    expect(sql).toContain("eva_undo_cleanup_test_data_20261019");
  });
});
