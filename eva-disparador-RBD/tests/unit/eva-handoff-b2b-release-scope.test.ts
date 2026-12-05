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

const scope = "eva_handoff_b2b_20261020";
const manifestPath = "docs/eden/specs/eva-handoff-b2b-release-20261020.json";
const migration = "20261020000400_eva_seller_handoff_brief.sql";

describe("handoff B2B release", () => {
  it("is one migration and the application, without Edge Functions", () => {
    const release = JSON.parse(read(manifestPath));
    expect(release.humanAuthorization.scope.migrations).toEqual([migration]);
    expect(release.humanAuthorization.scope.edgeFunctions).toEqual([]);
    expect(release.domains[scope]).toMatchObject({
      migrationsPrefix: ["20261020000400"],
      edgeFunctions: [],
      application: true,
    });
    expect(release.productionMutationAuthorized).toBe(false);
    expect(release.applyPolicy.edgeFunctionMutationForbidden).toBe(true);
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
    expect(step(workflow, "Select isolated handoff B2B manifest")).toContain(manifestPath);
    const guard = step(workflow, "Require exact handoff B2B release scope");
    expect(guard).toContain(`if: inputs.edge_manifest == '${scope}'`);
    expect(guard).toContain('test "${{ inputs.deploy_edge_functions }}" = false');
    expect(guard).toContain('test "${{ inputs.deploy_application }}" = true');
    expect(
      step(workflow, "Require terminal successful main certification for handoff B2B"),
    ).toContain("eva-handoff-b2b-main-certification.json");
  });
});
