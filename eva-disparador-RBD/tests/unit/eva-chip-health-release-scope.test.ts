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

const scope = "eva_chip_health_20261020";
const manifestPath = "docs/eden/specs/eva-chip-health-release-20261020.json";
const migration = "20261020000100_eva_blast_campaign_auto_resume.sql";
const functions = ["blast-processor", "uazapi-webhook", "device-connect", "device-status"];

describe("chip health release", () => {
  it("is one migration and four Edge Functions, without the application", () => {
    const release = JSON.parse(read(manifestPath));
    expect(release.humanAuthorization.scope.migrations).toEqual([migration]);
    expect(release.humanAuthorization.scope.edgeFunctions).toEqual(functions);
    expect(release.domains[scope]).toMatchObject({
      migrationsPrefix: ["20261020000100"],
      edgeFunctions: functions,
      application: false,
    });
    expect(release.productionMutationAuthorized).toBe(false);
    expect(read("docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json")).toContain(
      `"${scope}"`,
    );
    expect(fs.existsSync(path.join(root, "supabase/migrations", migration))).toBe(true);
    for (const fn of functions) {
      expect(fs.existsSync(path.join(root, "supabase/functions", fn, "index.ts")), fn).toBe(true);
    }
  });

  it("is guarded in the production workflow", () => {
    const workflow = read(".github/workflows/deploy-production.yml");
    expect(workflow).toContain(`- ${scope}`);
    expect(workflow).toContain(`${scope}) ;;`);
    expect(workflow).toContain(`inputs.edge_manifest == '${scope}' && '${scope}'`);
    expect(step(workflow, "Select isolated chip health manifest")).toContain(manifestPath);
    const guard = step(workflow, "Require exact chip health release scope");
    expect(guard).toContain(`if: inputs.edge_manifest == '${scope}'`);
    expect(guard).toContain('test "${{ inputs.deploy_application }}" = false');
    expect(
      step(workflow, "Require terminal successful main certification for chip health"),
    ).toContain("eva-chip-health-main-certification.json");
  });
});
