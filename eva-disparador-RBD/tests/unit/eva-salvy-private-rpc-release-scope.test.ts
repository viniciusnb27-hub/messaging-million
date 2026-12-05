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

const scope = "eva_salvy_private_rpc_20261020";
const manifestPath = "docs/eden/specs/eva-salvy-private-rpc-release-20261020.json";
const migration = "20261020230000_eva_salvy_private_rpc.sql";
const edgeFunctions = [
  "salvy-inventory-sync",
  "salvy-webhook",
  "salvy-provisioning",
  "salvy-reconnect",
];

describe("Salvy private RPC release", () => {
  it("is one migration and the four Salvy Edge Functions, no application", () => {
    const release = JSON.parse(read(manifestPath));
    expect(release.humanAuthorization.scope.migrations).toEqual([migration]);
    expect(release.humanAuthorization.scope.edgeFunctions).toEqual(edgeFunctions);
    expect(release.domains[scope]).toMatchObject({
      migrationsPrefix: ["20261020230000"],
      edgeFunctions,
      application: false,
    });
    expect(release.productionMutationAuthorized).toBe(false);
    expect(fs.existsSync(path.join(root, "supabase/migrations", migration))).toBe(true);
    // Sorts after the latest migration on main when it was written (inbound reset cutoff).
    expect(migration > "20261020210000_").toBe(true);
    for (const name of edgeFunctions)
      expect(fs.existsSync(path.join(root, "supabase/functions", name, "index.ts"))).toBe(true);
    expect(read("docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json")).toContain(
      `"${scope}"`,
    );
    expect(read("scripts/eden/prepare-pr156-ephemeral-migration-reconciliation.mjs")).toContain(
      `["${scope}", ["${scope}", ["20261020230000"]]]`,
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
    expect(step(workflow, "Select isolated Salvy private RPC manifest")).toContain(manifestPath);
    const guard = step(workflow, "Require exact Salvy private RPC release scope");
    expect(guard).toContain(`if: inputs.edge_manifest == '${scope}'`);
    expect(guard).toContain('test "${{ inputs.deploy_edge_functions }}" = true');
    expect(guard).toContain('test "${{ inputs.deploy_application }}" = false');
    expect(guard).not.toContain('test "${{ inputs.deploy_application }}" = true');
    expect(guard).toContain('test "${{ inputs.runtime_recreate }}" = false');
    expect(
      step(workflow, "Require terminal successful main certification for Salvy private RPC"),
    ).toContain(`${scope.replace(/_/g, "-")}-main-certification.json`);
  });
});
