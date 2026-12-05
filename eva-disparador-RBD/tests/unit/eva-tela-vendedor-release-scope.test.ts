// @vitest-environment node
import { describe, expect, it } from "vitest";
import { readFileSync } from "node:fs";

const manifestPath = "docs/eden/specs/eva-tela-vendedor-release-20261018.json";
const workflow = readFileSync(".github/workflows/deploy-production.yml", "utf8");
const scope = "eva_tela_vendedor_20261018";

function step(name: string) {
  const body = workflow.split(`      - name: ${name}\n`)[1];
  expect(body).toBeDefined();
  return body.split(/\n {6}- (?:name|uses):/)[0];
}

describe("EVA seller screen release", () => {
  it("is application-only", () => {
    const manifest = JSON.parse(readFileSync(manifestPath, "utf8"));
    expect(Object.keys(manifest.domains)).toEqual([scope]);
    expect(manifest.domains[scope]).toMatchObject({
      migrationsPrefix: [],
      migrations: [],
      edgeFunctions: [],
      application: true,
    });
    expect(manifest.externalEffects).toBe(false);
    expect(manifest.productionMutationAuthorized).toBe(false);
    expect(manifest.applyPolicy.providerActivationForbidden).toBe(true);
    expect(workflow).toContain(`          - ${scope}\n`);
    expect(workflow).toContain(`            ${scope}) ;;\n`);
    expect(step("Select isolated EVA seller screen manifest")).toContain(
      `BACKEND_MANIFEST=${manifestPath}`,
    );
  });

  it("allows only deploy_application in the workflow gate", () => {
    const guard = step("Require exact EVA seller screen app-only release scope");
    expect(guard).toContain(`if: inputs.edge_manifest == '${scope}'`);
    for (const input of [
      "preview_migrations",
      "apply_migrations",
      "deploy_edge_functions",
      "runtime_recreate",
      "mutate_runtime_environment",
      "rotate_scheduler_secret",
      "retire_private_llm",
      "configure_clinic_patient_return",
      "activate_patient_registration",
      "activate_aiqfome_catalog_canary",
    ]) {
      expect(guard).toContain(`test "\${{ inputs.${input} }}" = false`);
    }
    expect(guard).toContain('test "${{ inputs.deploy_application }}" = true');
  });

  it("requires completed successful main CI for the exact release SHA", () => {
    const certification = step(
      "Require terminal successful main certification for EVA seller screen",
    );
    expect(certification).toContain(`if: inputs.edge_manifest == '${scope}'`);
    expect(certification).toContain('-f head_sha="$RELEASE_SHA" -f branch=main -f event=push');
    expect(certification).toContain(
      '.head_sha == $sha and .status == "completed" and .conclusion == "success"',
    );
  });
});
