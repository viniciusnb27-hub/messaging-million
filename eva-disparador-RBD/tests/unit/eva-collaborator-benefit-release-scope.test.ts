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

const scope = "eva_collaborator_benefit_20261019";
const manifestPath = "docs/eden/specs/eva-collaborator-benefit-release-20261019.json";
const migration = "20261019210000_eva_collaborator_telemedicine_benefit.sql";

describe("collaborator telemedicine benefit release", () => {
  it("is one migration and the application, without Edge Functions", () => {
    const release = JSON.parse(read(manifestPath));
    expect(release.humanAuthorization.scope.migrations).toEqual([migration]);
    expect(release.domains[scope]).toMatchObject({
      migrationsPrefix: ["20261019210000"],
      edgeFunctions: [],
      application: true,
    });
    expect(release.productionMutationAuthorized).toBe(false);
    expect(release.applyPolicy.benefitGrantsNotIncluded).toBe(true);
    // Sorts after the cancellation fine release that lands before it.
    expect(migration > "20261019200000_").toBe(true);
    expect(read("docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json")).toContain(
      `"${scope}"`,
    );
  });

  it("is guarded in the production workflow", () => {
    const workflow = read(".github/workflows/deploy-production.yml");
    expect(workflow).toContain(`- ${scope}`);
    expect(workflow).toContain(`${scope}) ;;`);
    expect(workflow).toContain(`inputs.edge_manifest == '${scope}' && '${scope}'`);
    expect(step(workflow, "Select isolated collaborator telemedicine benefit manifest")).toContain(
      manifestPath,
    );
    const guard = step(workflow, "Require exact collaborator telemedicine benefit release scope");
    expect(guard).toContain(`if: inputs.edge_manifest == '${scope}'`);
    expect(guard).toContain('test "${{ inputs.deploy_edge_functions }}" = false');
    expect(
      step(
        workflow,
        "Require terminal successful main certification for collaborator telemedicine benefit",
      ),
    ).toContain("eva-collaborator-benefit-main-certification.json");
  });

  it("creates no contract, charge or receivable and grants only to signed-in callers", () => {
    const sql = read(`supabase/migrations/${migration}`);
    expect(sql).not.toMatch(
      /insert into public\.eva_finance_(contracts|installments|payments|receivables)/,
    );
    for (const signature of [
      "eva_collaborator_benefit_overview(uuid)",
      "eva_collaborator_benefit_grant(uuid,uuid,text,text)",
      "eva_collaborator_benefit_grant_all(uuid,text)",
      "eva_collaborator_benefit_revoke(uuid,uuid,text)",
    ]) {
      const escaped = signature.replace(/[()]/g, "\\$&");
      expect(sql).toMatch(
        new RegExp(`grant execute on function public\\.${escaped} to authenticated;`),
      );
      expect(sql).toMatch(
        new RegExp(`revoke all on function public\\.${escaped} from public,anon,service_role;`),
      );
    }
    expect(sql).toContain("private.eva_patient_principal_assert(p_empresa)");
  });
});
