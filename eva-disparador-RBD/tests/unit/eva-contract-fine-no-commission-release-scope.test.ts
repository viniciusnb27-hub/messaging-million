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

const scope = "eva_contract_fine_no_commission_20261019";
const manifestPath = "docs/eden/specs/eva-contract-fine-no-commission-release-20261019.json";
const migration = "20261019200000_eva_contract_fine_no_seller_commission.sql";

describe("contract fine without seller commission release", () => {
  it("is one migration and the application, without Edge Functions", () => {
    const release = JSON.parse(read(manifestPath));
    expect(release.humanAuthorization.scope.migrations).toEqual([migration]);
    expect(release.domains[scope]).toMatchObject({
      migrationsPrefix: ["20261019200000"],
      edgeFunctions: [],
      application: true,
    });
    expect(release.productionMutationAuthorized).toBe(false);
    expect(release.applyPolicy.franchiseShareExcluded).toBe(true);
    expect(fs.existsSync(path.join(root, "supabase/migrations", migration))).toBe(true);
    // Sorts after the latest migration live when it was written (privacy policy v2).
    expect(migration > "20261019190000_").toBe(true);
    expect(read("docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json")).toContain(
      `"${scope}"`,
    );
  });

  it("is guarded in the production workflow", () => {
    const workflow = read(".github/workflows/deploy-production.yml");
    expect(workflow).toContain(`- ${scope}`);
    expect(workflow).toContain(`${scope}) ;;`);
    expect(workflow).toContain(`inputs.edge_manifest == '${scope}' && '${scope}'`);
    expect(
      step(workflow, "Select isolated contract fine without seller commission manifest"),
    ).toContain(manifestPath);
    const guard = step(
      workflow,
      "Require exact contract fine without seller commission release scope",
    );
    expect(guard).toContain(`if: inputs.edge_manifest == '${scope}'`);
    expect(guard).toContain('test "${{ inputs.deploy_edge_functions }}" = false');
    for (const input of [
      "runtime_recreate",
      "mutate_runtime_environment",
      "rotate_scheduler_secret",
      "retire_private_llm",
      "configure_clinic_patient_return",
      "activate_patient_registration",
      "activate_aiqfome_catalog_canary",
    ])
      expect(guard).toContain(`test "\${{ inputs.${input} }}" = false`);
    expect(
      step(
        workflow,
        "Require terminal successful main certification for contract fine without seller commission",
      ),
    ).toContain("eva-contract-fine-no-commission-main-certification.json");
  });

  it("patches the seller commission and franchise share paths", () => {
    const sql = read(`supabase/migrations/${migration}`);
    for (const fn of [
      "private.eva_sales_payment_sequence(uuid,uuid)",
      "private.eva_sales_first_available_receivable(uuid)",
      "private.eva_finance_weekly_commission_snapshot(uuid,uuid,date,date,jsonb)",
      "private.eva_revenda_seller_commission(uuid,private.eva_business_units,uuid,date)",
      "private.eva_franchise_accrue_share_for_payment(uuid)",
      "public.eva_revenda_share_statement(uuid,uuid,date)",
    ])
      expect(sql).toContain(`'${fn}'::regprocedure`);
    expect(sql).toContain("drop function private.eva_fine_commission_patch");
  });
});
