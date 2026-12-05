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

const scope = "eva_pospago_cobranca_20261020";
const manifestPath = "docs/eden/specs/eva-postpaid-billing-fixes-release-20261020.json";
const migration = "20261019230200_eva_finance_postpaid_billing_fixes.sql";

describe("post-paid billing fixes release", () => {
  it("is one migration, asaas-payment-inbox-worker and the application", () => {
    const release = JSON.parse(read(manifestPath));
    expect(release.humanAuthorization.scope.migrations).toEqual([migration]);
    expect(release.domains[scope]).toMatchObject({
      migrationsPrefix: ["20261019230200"],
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
      `["${scope}", ["${scope}", ["20261019230200"]]]`,
    );
  });

  it("changes the overdue rule, the issue and the post-paid commission", () => {
    const sql = read(`supabase/migrations/${migration}`);
    expect(sql).toContain(
      "function private.eva_finance_postpaid_contract_overdue(p_contract_id uuid,p_today date)",
    );
    expect(sql).toContain("g.status='CREATED'");
    expect(sql).toContain(
      "function public.eva_finance_postpaid_invoices_issue(p_as_of date default null)",
    );
    expect(sql).toContain(
      "private.eva_revenda_seller_commission(uuid,private.eva_business_units,uuid,date)",
    );
    const worker = read("supabase/functions/_shared/finance-contract-provider.ts");
    // The database-only issue runs before the checkout permit check.
    expect(worker.indexOf("eva_finance_postpaid_invoices_issue_daily")).toBeLessThan(
      worker.indexOf("isCheckoutEffectsEnabled(dependencies.env"),
    );
  });
  it("is guarded in the production workflow", () => {
    const workflow = read(".github/workflows/deploy-production.yml");
    expect(workflow).toContain(`- ${scope}`);
    expect(workflow).toContain(`${scope}) ;;`);
    expect(workflow).toContain(`inputs.edge_manifest == '${scope}' && '${scope}'`);
    expect(step(workflow, "Select isolated post-paid billing fixes manifest")).toContain(
      manifestPath,
    );
    const guard = step(workflow, "Require exact post-paid billing fixes release scope");
    expect(guard).toContain(`if: inputs.edge_manifest == '${scope}'`);
    expect(guard).toContain('test "${{ inputs.deploy_edge_functions }}" = true');
    expect(guard).toContain('test "${{ inputs.runtime_recreate }}" = false');
    expect(
      step(workflow, "Require terminal successful main certification for post-paid billing fixes"),
    ).toContain(`${scope.replace(/_/g, "-")}-main-certification.json`);
  });
});
