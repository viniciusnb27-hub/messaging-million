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

const scope = "eva_dispatch_capacity_20261020";
const manifestPath = "docs/eden/specs/eva-dispatch-capacity-release-20261020.json";
const migration = "20261020000300_eva_dispatch_capacity.sql";

describe("dispatch capacity release", () => {
  it("is one migration, blast-processor and the application", () => {
    const release = JSON.parse(read(manifestPath));
    expect(release.humanAuthorization.scope.migrations).toEqual([migration]);
    expect(release.humanAuthorization.scope.edgeFunctions).toEqual(["blast-processor"]);
    expect(release.domains[scope]).toMatchObject({
      migrationsPrefix: ["20261020000300"],
      edgeFunctions: ["blast-processor"],
      application: true,
    });
    expect(release.productionMutationAuthorized).toBe(false);
    expect(release.applyPolicy.dailyChipCapsUnchanged).toBe(true);
    expect(read("docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json")).toContain(
      `"${scope}"`,
    );
    expect(fs.existsSync(path.join(root, "supabase/migrations", migration))).toBe(true);
  });

  it("is guarded in the production workflow", () => {
    const workflow = read(".github/workflows/deploy-production.yml");
    expect(workflow).toContain(`- ${scope}`);
    expect(workflow).toContain(`${scope}) ;;`);
    expect(workflow).toContain(`inputs.edge_manifest == '${scope}' && '${scope}'`);
    expect(step(workflow, "Select isolated dispatch capacity manifest")).toContain(manifestPath);
    const guard = step(workflow, "Require exact dispatch capacity release scope");
    expect(guard).toContain(`if: inputs.edge_manifest == '${scope}'`);
    expect(guard).toContain('test "${{ inputs.deploy_application }}" = true');
    expect(
      step(workflow, "Require terminal successful main certification for dispatch capacity"),
    ).toContain("eva-dispatch-capacity-main-certification.json");
  });
});
