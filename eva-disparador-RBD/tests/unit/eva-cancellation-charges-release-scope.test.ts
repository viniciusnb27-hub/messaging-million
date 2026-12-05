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

const scope = "eva_cancelamento_cobranca_20261020";
const manifestPath = "docs/eden/specs/eva-cancellation-charges-release-20261020.json";
const migration = "20261019230400_eva_finance_cancellation_charges.sql";

describe("cancellation charges release", () => {
  it("is one migration and the application, without Edge Functions", () => {
    const release = JSON.parse(read(manifestPath));
    expect(release.humanAuthorization.scope.migrations).toEqual([migration]);
    expect(release.domains[scope]).toMatchObject({
      migrationsPrefix: ["20261019230400"],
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
    // Prettier may wrap the entry, so match it without whitespace.
    expect(
      read("scripts/eden/prepare-pr156-ephemeral-migration-reconciliation.mjs").replace(/\s+/g, ""),
    ).toContain(`["${scope}",["${scope}",["20261019230400"]]`);
  });

  it("patches the portal PIX, the post-cancel events, the withdrawal and the cancel review", () => {
    const sql = read(`supabase/migrations/${migration}`);
    for (const fn of [
      "private.eva_patient_plan_subscription_inbox(uuid)",
      "public.eva_patient_plan_cancel(uuid,text,text,text)",
      "public.eva_finance_contract_provider_claim(uuid,uuid,text,integer)",
    ])
      expect(sql).toContain(`'${fn}'::regprocedure`);
    expect(sql).toContain("'public.eva_patient_plan_financial_context()'::regprocedure");
    for (const code of [
      "payment_after_cancellation_refund_required",
      "withdrawal_refund_required",
      "asaas_subscription_cancel_review",
    ])
      expect(sql).toContain(code);
    expect(sql).toContain("drop function private.eva_cancellation_patch");
  });
  it("is guarded in the production workflow", () => {
    const workflow = read(".github/workflows/deploy-production.yml");
    expect(workflow).toContain(`- ${scope}`);
    expect(workflow).toContain(`${scope}) ;;`);
    expect(workflow).toContain(`inputs.edge_manifest == '${scope}' && '${scope}'`);
    expect(step(workflow, "Select isolated cancellation charges manifest")).toContain(manifestPath);
    const guard = step(workflow, "Require exact cancellation charges release scope");
    expect(guard).toContain(`if: inputs.edge_manifest == '${scope}'`);
    expect(guard).toContain('test "${{ inputs.deploy_edge_functions }}" = false');
    expect(guard).toContain('test "${{ inputs.runtime_recreate }}" = false');
    expect(
      step(workflow, "Require terminal successful main certification for cancellation charges"),
    ).toContain(`${scope.replace(/_/g, "-")}-main-certification.json`);
  });
});
