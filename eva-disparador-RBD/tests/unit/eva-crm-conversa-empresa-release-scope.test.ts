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

const scope = "eva_crm_conversa_empresa_20261020";
const manifestPath = "docs/eden/specs/eva-crm-conversa-empresa-release-20261020.json";
const migration = "20261019230000_eva_crm_conversa_empresa.sql";

describe("CRM conversation company scope release", () => {
  it("is one migration, process-message, transfer-on-pause and the application", () => {
    const release = JSON.parse(read(manifestPath));
    expect(release.humanAuthorization.scope.migrations).toEqual([migration]);
    expect(release.domains[scope]).toMatchObject({
      migrationsPrefix: ["20261019230000"],
      edgeFunctions: ["process-message", "transfer-on-pause"],
      application: true,
    });
    expect(release.productionMutationAuthorized).toBe(false);
    expect(release.applyPolicy.identityBackfillNotIncluded).toBe(true);
    expect(fs.existsSync(path.join(root, "supabase/migrations", migration))).toBe(true);
    // Production refuses a migration older than its latest one.
    const earlier = fs
      .readdirSync(path.join(root, "supabase/migrations"))
      .filter((file) => file.startsWith("20261019220000"));
    expect(earlier.length).toBe(1);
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
    expect(step(workflow, "Select isolated CRM conversation company scope manifest")).toContain(
      manifestPath,
    );
    const guard = step(workflow, "Require exact CRM conversation company scope release scope");
    expect(guard).toContain(`if: inputs.edge_manifest == '${scope}'`);
    expect(guard).toContain('test "${{ inputs.deploy_edge_functions }}" = true');
    for (const input of fenceInputs)
      expect(guard).toContain(`test "\${{ inputs.${input} }}" = false`);
    const certification = step(
      workflow,
      "Require terminal successful main certification for CRM conversation company scope",
    );
    expect(certification).toContain('-f head_sha="$RELEASE_SHA" -f branch=main -f event=push');
    expect(certification).toContain("eva-crm-conversa-empresa-main-certification.json");
  });

  it("checks the company on every conversation control path and never runs the backfill", () => {
    const sql = read(`supabase/migrations/${migration}`);
    expect(
      sql.match(/private\.crm_has_empresa_access\(v_conversation\.empresa_id\)/g),
    ).toHaveLength(2);
    expect(sql).toContain("and private.crm_has_empresa_access(c.empresa_id)");
    expect(sql).not.toMatch(/errcode = '409'/);
    // No regexp_replace with the old '\\D' (a literal backslash); the header only quotes it.
    expect(sql).not.toContain("'\\\\D', ''");
    expect(sql).toMatch(
      /grant execute on function private\.eva_crm_phone_identity_backfill_20261019\(uuid, boolean, integer\)\s+to service_role;/,
    );
    // Defined, never called by the migration itself.
    expect(sql.match(/eva_crm_phone_identity_backfill_20261019\(/g)).toHaveLength(3);
    expect(sql).not.toMatch(/^\s*select\s+private\.eva_crm_phone_identity_backfill/im);
  });
});
