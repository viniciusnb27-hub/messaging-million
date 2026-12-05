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

const scope = "eva_lsx_sync_retry_20261020";
const manifestPath = "docs/eden/specs/eva-lsx-sync-retry-release-20261020.json";
const migration = "20261019230300_eva_clinic_financial_sync_retry.sql";

describe("LSX sync retry release", () => {
  it("is one migration, asaas-payment-inbox-worker and the application", () => {
    const release = JSON.parse(read(manifestPath));
    expect(release.humanAuthorization.scope.migrations).toEqual([migration]);
    expect(release.domains[scope]).toMatchObject({
      migrationsPrefix: ["20261019230300"],
      edgeFunctions: ["asaas-payment-inbox-worker"],
      application: true,
    });
    expect(release.productionMutationAuthorized).toBe(false);
    expect(fs.existsSync(path.join(root, "supabase/migrations", migration))).toBe(true);
    // Sorts after the latest migration on main when it was written (test data cleanup).
    expect(migration > "20261019220000_").toBe(true);
    expect(read("docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json")).toContain(
      `"${scope}"`,
    );
    expect(read("scripts/eden/prepare-pr156-ephemeral-migration-reconciliation.mjs")).toContain(
      `["${scope}", ["${scope}", ["20261019230300"]]]`,
    );
  });

  it("retries UNKNOWN records with spacing and includes courtesy accounts", () => {
    const sql = read(`supabase/migrations/${migration}`);
    expect(sql).toContain("add column if not exists next_attempt_at timestamptz");
    expect(sql).toContain("'COURTESY'");
    expect(sql).toContain("lsx_sync_retrying");
    expect(sql).toContain("drop function private.eva_clinic_sync_retry_patch");
    const worker = read("supabase/functions/_shared/clinic-financial-sync-worker.ts");
    expect(worker).toContain('suspension === "manual_review"');
  });
  it("is guarded in the production workflow", () => {
    const workflow = read(".github/workflows/deploy-production.yml");
    expect(workflow).toContain(`- ${scope}`);
    expect(workflow).toContain(`${scope}) ;;`);
    expect(workflow).toContain(`inputs.edge_manifest == '${scope}' && '${scope}'`);
    expect(step(workflow, "Select isolated LSX sync retry manifest")).toContain(manifestPath);
    const guard = step(workflow, "Require exact LSX sync retry release scope");
    expect(guard).toContain(`if: inputs.edge_manifest == '${scope}'`);
    expect(guard).toContain('test "${{ inputs.deploy_edge_functions }}" = true');
    expect(guard).toContain('test "${{ inputs.runtime_recreate }}" = false');
    expect(
      step(workflow, "Require terminal successful main certification for LSX sync retry"),
    ).toContain(`${scope.replace(/_/g, "-")}-main-certification.json`);
  });
});
