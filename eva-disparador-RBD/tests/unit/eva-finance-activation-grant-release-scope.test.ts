// @vitest-environment node
import { describe, expect, it } from "vitest";
import { spawnSync } from "node:child_process";
import { readFileSync } from "node:fs";

const manifestPath = "docs/eden/specs/eva-finance-activation-grant-release-20261020.json";
const packagePath = "docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json";
const migrationPath =
  "supabase/migrations/20261020200100_eva_finance_activation_readonly_authority.sql";
const workflow = readFileSync(".github/workflows/deploy-production.yml", "utf8");
const scope = "eva_finance_activation_grant_20261020";
const migrations = ["20261020200100_eva_finance_activation_readonly_authority.sql"];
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
  const guard = step(
    "Require exact finance activation read-only grant migration-only release scope",
  );
  const script = guard
    .split("        run: |\n")[1]
    .split("\n")
    .map((line) => line.replace(/^ {10}/, ""))
    .join("\n")
    .replace(/\$\{\{ inputs\.([a-z_]+) \}\}/g, (_match, name) => values[name] ?? "false");
  return spawnSync("bash", ["-c", script], { encoding: "utf8", timeout: 5000 });
}

describe("finance activation read-only grant release", () => {
  it("ships one migration, no application and no Edge Function", () => {
    const manifest = JSON.parse(readFileSync(manifestPath, "utf8"));
    expect(Object.keys(manifest.domains)).toEqual([scope]);
    expect(manifest.domains[scope]).toMatchObject({
      migrationsPrefix: ["20261020200100"],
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
    expect(step("Select isolated finance activation read-only grant manifest")).toContain(
      `BACKEND_MANIFEST=${manifestPath}`,
    );
  });

  it("packages the migration once, without Edge Functions", () => {
    const backend = JSON.parse(readFileSync(packagePath, "utf8"));
    expect(backend.domains[scope].migrationsPrefix).toEqual(["20261020200100"]);
    expect(backend.domains[scope].edgeFunctions).toEqual([]);
  });

  it("allows only a migration preview run or the exact migration apply run", () => {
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
      "Require terminal successful main certification for finance activation read-only grant",
    );
    expect(certification).toContain(`if: inputs.edge_manifest == '${scope}'`);
    expect(certification).toContain('-f head_sha="$RELEASE_SHA" -f branch=main -f event=push');
    expect(certification).toContain(
      '.head_sha == $sha and .status == "completed" and .conclusion == "success"',
    );
  });

  it("the migration only grants EXECUTE to the read-only role, guarded by its existence", () => {
    const sql = readFileSync(migrationPath, "utf8")
      .split(/\r?\n/)
      .filter((line) => !line.trimStart().startsWith("--"))
      .join("\n");
    expect(sql).toContain("pg_roles where rolname = 'supabase_read_only_user'");
    expect(sql).not.toMatch(/\b(revoke|delete|truncate|drop|alter|create)\b/i);
    expect(sql).not.toMatch(/\b(anon|authenticated|service_role)\b/);
    expect(sql.match(/grant execute on function/gi)).toHaveLength(3);
  });
});
