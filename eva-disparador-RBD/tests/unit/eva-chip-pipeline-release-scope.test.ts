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

const scope = "eva_chip_pipeline_20261020";
const manifestPath = "docs/eden/specs/eva-chip-pipeline-release-20261020.json";
const migration = "20261020000000_eva_chip_pipeline.sql";

describe("chip pipeline release", () => {
  it("is one migration and one Edge Function, without the application", () => {
    const release = JSON.parse(read(manifestPath));
    expect(release.humanAuthorization.scope.migrations).toEqual([migration]);
    expect(release.humanAuthorization.scope.edgeFunctions).toEqual(["chip-pipeline"]);
    expect(release.domains[scope]).toMatchObject({
      migrationsPrefix: ["20261020000000"],
      edgeFunctions: ["chip-pipeline"],
      application: false,
    });
    expect(release.productionMutationAuthorized).toBe(false);
    expect(release.applyPolicy.numberPurchaseNotIncluded).toBe(true);
    // Sorts after the last production migration of 19/10.
    expect(migration > "20261019230000_").toBe(true);
    expect(read("docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json")).toContain(
      `"${scope}"`,
    );
    expect(fs.existsSync(path.join(root, "supabase/migrations", migration))).toBe(true);
    expect(fs.existsSync(path.join(root, "supabase/functions/chip-pipeline/index.ts"))).toBe(true);
  });

  it("is guarded in the production workflow", () => {
    const workflow = read(".github/workflows/deploy-production.yml");
    expect(workflow).toContain(`- ${scope}`);
    expect(workflow).toContain(`${scope}) ;;`);
    expect(workflow).toContain(`inputs.edge_manifest == '${scope}' && '${scope}'`);
    expect(step(workflow, "Select isolated chip pipeline manifest")).toContain(manifestPath);
    const guard = step(workflow, "Require exact chip pipeline release scope");
    expect(guard).toContain(`if: inputs.edge_manifest == '${scope}'`);
    expect(guard).toContain('test "${{ inputs.deploy_application }}" = false');
    expect(guard).toContain('test "${{ inputs.mutate_runtime_environment }}" = false');
    expect(
      step(workflow, "Require terminal successful main certification for chip pipeline"),
    ).toContain("eva-chip-pipeline-main-certification.json");
  });

  it("registers the Edge Function with JWT verification and in the inventory", () => {
    expect(read("supabase/config.toml")).toMatch(
      /\[functions\.chip-pipeline]\s*\r?\nverify_jwt = true/,
    );
    const inventory = JSON.parse(read("supabase/functions/inventory.json"));
    expect(inventory.functions["chip-pipeline"].verify_jwt).toBe(true);
  });
});
