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

const scope = "eva_financeiro_datas_sp_20261020";
const manifestPath = "docs/eden/specs/eva-finance-sao-paulo-dates-release-20261020.json";
const migration = "20261019230100_eva_finance_sao_paulo_dates.sql";

describe("finance São Paulo dates release", () => {
  it("is one migration and the application, without Edge Functions", () => {
    const release = JSON.parse(read(manifestPath));
    expect(release.humanAuthorization.scope.migrations).toEqual([migration]);
    expect(release.domains[scope]).toMatchObject({
      migrationsPrefix: ["20261019230100"],
      edgeFunctions: [],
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
      `["${scope}", ["${scope}", ["20261019230100"]]]`,
    );
  });

  it("patches every UTC date reader in São Paulo time and drops its helper", () => {
    const sql = read(`supabase/migrations/${migration}`);
    for (const fn of [
      "public.eva_finance_asaas_payment_inbox_process(integer)",
      "public.eva_finance_contract_receivables_inbox_process(uuid,text,integer)",
      "private.eva_patient_plan_subscription_period(uuid,text,date)",
      "private.eva_patient_plan_financial_state_base(uuid,uuid,uuid)",
      "private.eva_patient_plan_subscription_restrict(uuid)",
      "public.eva_finance_command_center(uuid,date,date)",
    ])
      expect(sql).toContain(`'${fn}'::regprocedure`);
    expect(sql).toContain("drop function private.eva_sp_date_patch");
  });
  it("is guarded in the production workflow", () => {
    const workflow = read(".github/workflows/deploy-production.yml");
    expect(workflow).toContain(`- ${scope}`);
    expect(workflow).toContain(`${scope}) ;;`);
    expect(workflow).toContain(`inputs.edge_manifest == '${scope}' && '${scope}'`);
    expect(step(workflow, "Select isolated finance Sao Paulo dates manifest")).toContain(
      manifestPath,
    );
    const guard = step(workflow, "Require exact finance Sao Paulo dates release scope");
    expect(guard).toContain(`if: inputs.edge_manifest == '${scope}'`);
    expect(guard).toContain('test "${{ inputs.deploy_edge_functions }}" = false');
    expect(guard).toContain('test "${{ inputs.runtime_recreate }}" = false');
    expect(
      step(workflow, "Require terminal successful main certification for finance Sao Paulo dates"),
    ).toContain(`${scope.replace(/_/g, "-")}-main-certification.json`);
  });
});
