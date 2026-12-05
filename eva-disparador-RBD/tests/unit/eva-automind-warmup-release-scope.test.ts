import fs from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";

const root = path.resolve(__dirname, "../..");
const read = (file: string) => fs.readFileSync(path.join(root, file), "utf8");
const step = (workflow: string, name: string) => {
  const start = workflow.indexOf(`      - name: ${name}`);
  expect(start, `workflow step exists: ${name}`).not.toBe(-1);
  const end = workflow.indexOf("\n      - ", start + 1);
  return workflow.slice(start, end);
};

const scope = "eva_automind_warmup_20261020";
const manifestPath = "docs/eden/specs/eva-automind-warmup-release-20261020.json";
const migration = "20261020220000_eva_automind_warmup.sql";
const functions = ["automind-warmup", "warmup-engine", "chip-pipeline"];

describe("Automind warm-up release", () => {
  it("is one migration, three Edge Functions and the application", () => {
    const release = JSON.parse(read(manifestPath));
    expect(release.humanAuthorization.scope.migrations).toEqual([migration]);
    expect(release.humanAuthorization.scope.edgeFunctions).toEqual(functions);
    expect(Object.keys(release.domains)).toEqual([scope]);
    expect(release.domains[scope]).toMatchObject({
      migrationsPrefix: ["20261020220000"],
      migrations: [migration],
      edgeFunctions: functions,
      application: true,
    });
    expect(release.productionMutationAuthorized).toBe(false);
    expect(release.externalEffects).toBe(false);
    expect(release.applyPolicy.customerMessagesNotIncluded).toBe(true);
    expect(release.applyPolicy.secretsMutationForbidden).toBe(true);
    expect(release.applyPolicy.requiresAppliedReleases).toEqual([
      "eva_chip_pipeline_20261020",
      "eva_warmup_engine_20261020",
    ]);
    const backend = JSON.parse(
      read("docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json"),
    );
    expect(backend.domains[scope]).toMatchObject({
      state: "CANDIDATE_REQUIRES_CERTIFICATION",
      migrationsPrefix: ["20261020220000"],
      edgeFunctions: ["automind-warmup"],
    });
    expect(read("scripts/eden/prepare-pr156-ephemeral-migration-reconciliation.mjs")).toContain(
      `["${scope}", ["${scope}", ["20261020220000"]]]`,
    );
    expect(fs.existsSync(path.join(root, "supabase/migrations", migration))).toBe(true);
    for (const fn of functions)
      expect(fs.existsSync(path.join(root, "supabase/functions", fn, "index.ts")), fn).toBe(true);
  });

  it("is the last migration of the repository (after everything pending)", () => {
    const migrations = fs
      .readdirSync(path.join(root, "supabase/migrations"))
      .filter((file) => file.endsWith(".sql"))
      .sort();
    expect(migrations.indexOf(migration)).toBeGreaterThan(
      migrations.indexOf("20261020210000_eva_inbound_reset_cutoff.sql"),
    );
  });

  it("is guarded in the production workflow", () => {
    const workflow = read(".github/workflows/deploy-production.yml");
    expect(workflow).toContain(`- ${scope}`);
    expect(workflow).toContain(`${scope}) ;;`);
    expect(workflow).toContain(`inputs.edge_manifest == '${scope}' && '${scope}'`);
    expect(step(workflow, "Select isolated Automind warm-up manifest")).toContain(manifestPath);
    const guard = step(workflow, "Require exact Automind warm-up release scope");
    expect(guard).toContain(`if: inputs.edge_manifest == '${scope}'`);
    expect(guard).toContain('test "${{ inputs.deploy_application }}" = true');
    expect(guard).toContain('test "${{ inputs.mutate_runtime_environment }}" = false');
    expect(
      step(workflow, "Require terminal successful main certification for Automind warm-up"),
    ).toContain("eva-automind-warmup-main-certification.json");
  });

  it("registers the Edge Function with handler-verified auth and in the inventory", () => {
    expect(read("supabase/config.toml")).toMatch(
      /\[functions\.automind-warmup]\s*\r?\nverify_jwt = false/,
    );
    const inventory = JSON.parse(read("supabase/functions/inventory.json"));
    expect(inventory.functions["automind-warmup"].auth_mode).toBe("handler_verified_user_jwt");
    expect(read("supabase/functions/automind-warmup/index.ts")).toContain("requireUser(request)");
  });
});
