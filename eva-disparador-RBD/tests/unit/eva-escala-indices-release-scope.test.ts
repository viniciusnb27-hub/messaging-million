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

const scope = "eva_escala_indices_20261019";
const manifestPath = "docs/eden/specs/eva-escala-indices-release-20261019.json";
const migration = "20261020010000_eva_escala_indices_60mil.sql";

describe("scale indexes (escala 60 mil) release", () => {
  it("is one migration only, without application or Edge Functions", () => {
    const release = JSON.parse(read(manifestPath));
    expect(release.humanAuthorization.scope.migrations).toEqual([migration]);
    expect(release.domains[scope]).toMatchObject({
      migrationsPrefix: ["20261020010000"],
      edgeFunctions: [],
      application: false,
    });
    expect(release.productionMutationAuthorized).toBe(false);
    expect(fs.existsSync(path.join(root, "supabase/migrations", migration))).toBe(true);
    // Sorts after the latest migration on main when it was written (chip pipeline).
    expect(migration > "20261020000000_").toBe(true);
    expect(read("docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json")).toContain(
      `"${scope}"`,
    );
  });

  it("is guarded in the production workflow as migration-only", () => {
    const workflow = read(".github/workflows/deploy-production.yml");
    expect(workflow).toContain(`- ${scope}`);
    expect(workflow).toContain(`${scope}) ;;`);
    expect(workflow).toContain(`inputs.edge_manifest == '${scope}' && '${scope}'`);
    expect(step(workflow, "Select isolated scale indexes (escala 60 mil) manifest")).toContain(
      manifestPath,
    );
    const guard = step(
      workflow,
      "Require exact scale indexes (escala 60 mil) migration-only release scope",
    );
    expect(guard).toContain(`if: inputs.edge_manifest == '${scope}'`);
    expect(guard).toContain('test "${{ inputs.deploy_edge_functions }}" = false');
    expect(guard).toContain('test "${{ inputs.deploy_application }}" = false');
    expect(
      step(
        workflow,
        "Require terminal successful main certification for scale indexes (escala 60 mil)",
      ),
    ).toContain("eva-escala-indices-main-certification.json");
  });

  it("only creates indexes, each behind an existence check", () => {
    const sql = read(`supabase/migrations/${migration}`);
    const body = sql.replace(/^--.*$/gm, "");
    expect(body).not.toMatch(/\b(drop|alter)\s+(table|policy|index)\b/i);
    expect(body).not.toMatch(/\b(create|alter)\s+policy\b/i);
    expect(body).not.toMatch(/\b(insert|update|delete)\s+(into|from|public\.|private\.)/i);
    expect(body).not.toMatch(/\bgrant\b/i);
    expect(body).toContain("create index if not exists %I on %s %s");
    expect(body).toContain("to_regclass(p_table) is null");
    expect(body).toContain("drop function private.eva_escala_index(text, text, text[], text);");
    for (const name of [
      "agent_message_jobs_processing_claimed_idx",
      "agent_message_jobs_agent_id_idx",
      "eva_whatsapp_agent_reply_scopes_claim_idx",
      "eva_client_auth_links_user_idx",
      "eva_finance_receivables_contract_idx",
      "eva_finance_payments_installment_idx",
      "eva_finance_contracts_lead_idx",
      "crm_leads_empresa_created_idx",
      "crm_leads_contact_number_digits_idx",
      "message_delivery_outbox_idempotency_prefix_idx",
    ])
      expect(body).toContain(`'${name}'`);
  });
});
