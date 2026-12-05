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
const fenceInputs = [
  "runtime_recreate",
  "mutate_runtime_environment",
  "rotate_scheduler_secret",
  "retire_private_llm",
  "configure_clinic_patient_return",
  "activate_patient_registration",
  "activate_aiqfome_catalog_canary",
];

const scope = "patient_contract_asaas_20261019";
const manifestPath = "docs/eden/specs/eva-patient-contract-asaas-release-20261019.json";
const migration = "20261019160000_eva_finance_contract_provider_steps.sql";

describe("patient contract Asaas provider steps release", () => {
  it("is one migration, the inbox worker and the application, after the contract terms", () => {
    const release = JSON.parse(read(manifestPath));
    expect(release.humanAuthorization.scope.migrations).toEqual([migration]);
    expect(release.domains[scope]).toMatchObject({
      migrationsPrefix: ["20261019160000"],
      edgeFunctions: ["asaas-payment-inbox-worker"],
      application: true,
    });
    expect(release.productionMutationAuthorized).toBe(false);
    expect(release.applyPolicy.requiresAppliedReleases).toEqual([
      "patient_contract_terms_20261019",
      "executive_bi_unit_results_20261018",
    ]);
    expect(release.applyPolicy.checkoutEffectPermitActivationNotIncluded).toBe(true);
    expect(fs.existsSync(path.join(root, "supabase/migrations", migration))).toBe(true);
    // Production refuses a migration older than its latest one: this sorts
    // after the contract terms (2026101914xxxx) and the BI release (150000).
    const earlier = fs
      .readdirSync(path.join(root, "supabase/migrations"))
      .filter((file) => file.startsWith("20261019140") || file.startsWith("20261019150000"));
    expect(earlier.length).toBeGreaterThanOrEqual(4);
    for (const file of earlier) expect(file < migration).toBe(true);
    const substrate = JSON.parse(
      read("docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json"),
    );
    expect(JSON.stringify(substrate)).toContain(`"${scope}"`);
  });

  it("is guarded in the production workflow", () => {
    const workflow = read(".github/workflows/deploy-production.yml");
    expect(workflow).toContain(`- ${scope}`);
    expect(workflow).toContain(`${scope}) ;;`);
    expect(workflow).toContain(`inputs.edge_manifest == '${scope}' && '${scope}'`);
    expect(
      step(workflow, "Select isolated patient contract Asaas provider steps manifest"),
    ).toContain(manifestPath);
    const guard = step(
      workflow,
      "Require exact patient contract Asaas provider steps release scope",
    );
    expect(guard).toContain(`if: inputs.edge_manifest == '${scope}'`);
    expect(guard).toContain('test "${{ inputs.deploy_edge_functions }}" = true');
    for (const input of fenceInputs)
      expect(guard).toContain(`test "\${{ inputs.${input} }}" = false`);
    const certification = step(
      workflow,
      "Require terminal successful main certification for patient contract Asaas provider steps",
    );
    expect(certification).toContain('-f head_sha="$RELEASE_SHA" -f branch=main -f event=push');
    expect(certification).toContain("patient-contract-asaas-main-certification.json");
  });

  it("keeps the contract terms release guard and certification complete", () => {
    const workflow = read(".github/workflows/deploy-production.yml");
    const guard = step(
      workflow,
      "Require exact patient contract fidelity and Terms of Use release scope",
    );
    expect(guard).toContain('test "${{ inputs.deploy_edge_functions }}" = false');
    for (const input of fenceInputs)
      expect(guard).toContain(`test "\${{ inputs.${input} }}" = false`);
    expect(
      step(
        workflow,
        "Require terminal successful main certification for patient contract fidelity and Terms of Use",
      ),
    ).toContain("patient-contract-terms-main-certification.json");
    expect(
      step(
        workflow,
        "Require terminal successful main certification for EVA franchise sales readiness",
      ),
    ).toContain("eva-franquia-vendas-main-certification.json");
  });

  it("grants the provider RPCs to the service role only", () => {
    const sql = read(`supabase/migrations/${migration}`);
    for (const signature of [
      "eva_finance_contract_provider_claim(uuid,uuid,text,integer)",
      "eva_finance_contract_provider_cancel_finish(uuid,uuid,text,text)",
      "eva_finance_contract_provider_charge_finish(uuid,uuid,text,jsonb,text)",
      "eva_finance_contract_receivables_inbox_process(uuid,text,integer)",
      "eva_finance_postpaid_invoices_issue_daily()",
    ]) {
      const escaped = signature.replace(/[()]/g, "\\$&");
      expect(sql).toMatch(
        new RegExp(`grant execute on function public\\.${escaped} to service_role;`),
      );
      expect(sql).not.toMatch(new RegExp(`${escaped} to (anon|authenticated)`));
    }
    // Receipts of fines and invoices never create clinical entitlements.
    expect(sql).not.toMatch(/insert into public\.eva_clinic_entitlements/);
    expect(sql).not.toMatch(/insert into private\.eva_finance_asaas_payment_correlations/);
  });
});
