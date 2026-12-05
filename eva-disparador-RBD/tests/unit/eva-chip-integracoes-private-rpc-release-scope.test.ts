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

const scope = "eva_chip_integracoes_private_rpc_20261020";
const manifestPath = "docs/eden/specs/eva-chip-integracoes-private-rpc-release-20261020.json";
const migration = "20261020230100_eva_chip_integracoes_private_rpc.sql";
const edgeFunctions = ["chip-pipeline", "integration-connection-check", "integration-readiness"];

describe("Chip and integrations private RPC release", () => {
  it("is one migration and the three chip and integration Edge Functions, no application", () => {
    const release = JSON.parse(read(manifestPath));
    expect(release.humanAuthorization.scope.migrations).toEqual([migration]);
    expect(release.humanAuthorization.scope.edgeFunctions).toEqual(edgeFunctions);
    expect(release.domains[scope]).toMatchObject({
      migrationsPrefix: ["20261020230100"],
      edgeFunctions,
      application: false,
    });
    expect(release.productionMutationAuthorized).toBe(false);
    expect(fs.existsSync(path.join(root, "supabase/migrations", migration))).toBe(true);
    // Sorts after the latest migration on main when it was written (Salvy private RPC, PR 1).
    expect(migration > "20261020230000_").toBe(true);
    for (const name of edgeFunctions)
      expect(fs.existsSync(path.join(root, "supabase/functions", name, "index.ts"))).toBe(true);
    expect(read("docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json")).toContain(
      `"${scope}"`,
    );
    // Prettier may wrap the entry over several lines.
    expect(read("scripts/eden/prepare-pr156-ephemeral-migration-reconciliation.mjs")).toMatch(
      new RegExp(String.raw`\[\s*"${scope}",\s*\[\s*"${scope}",\s*\[\s*"20261020230100"\s*\]\s*\]`),
    );
  });

  it("does not expose the private schema", () => {
    const sql = read(`supabase/migrations/${migration}`);
    expect(sql).not.toMatch(/pgrst\.db_schemas|alter role authenticator/i);
    expect(sql).not.toMatch(/grant usage on schema private/i);
  });

  it("is guarded in the production workflow without the application", () => {
    const workflow = read(".github/workflows/deploy-production.yml");
    expect(workflow).toContain(`- ${scope}`);
    expect(workflow).toContain(`${scope}) ;;`);
    expect(workflow).toContain(`inputs.edge_manifest == '${scope}' && '${scope}'`);
    expect(step(workflow, "Select isolated chip integrations private RPC manifest")).toContain(
      manifestPath,
    );
    const guard = step(workflow, "Require exact chip integrations private RPC release scope");
    expect(guard).toContain(`if: inputs.edge_manifest == '${scope}'`);
    expect(guard).toContain('test "${{ inputs.deploy_edge_functions }}" = true');
    expect(guard).toContain('test "${{ inputs.deploy_application }}" = false');
    expect(guard).not.toContain('test "${{ inputs.deploy_application }}" = true');
    expect(guard).toContain('test "${{ inputs.runtime_recreate }}" = false');
    expect(
      step(
        workflow,
        "Require terminal successful main certification for chip integrations private RPC",
      ),
    ).toContain(`${scope.replace(/_/g, "-")}-main-certification.json`);
  });
});
