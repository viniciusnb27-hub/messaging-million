// @vitest-environment node
import { describe, expect, it } from "vitest";
import { spawnSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { skipWithoutBash } from "../host-capabilities";

const manifestPath = "docs/eden/specs/eva-asaas-golive-release-20261016.json";
const packagePath = "docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json";
const workflow = readFileSync(".github/workflows/deploy-production.yml", "utf8");
const scope = "eva_asaas_golive_20261016";
const functions = ["asaas-payment-inbox-worker"];
const mustBeFalse = [
  "apply_migrations",
  "preview_migrations",
  "runtime_recreate",
  "mutate_runtime_environment",
  "rotate_scheduler_secret",
  "retire_private_llm",
  "configure_clinic_patient_return",
  "activate_aiqfome_catalog_canary",
  "activate_patient_registration",
];
const mustBeTrue = ["deploy_edge_functions", "deploy_application"];

function step(name: string) {
  const body = workflow.split(`      - name: ${name}\n`)[1];
  expect(body).toBeDefined();
  return body.split(/\n {6}- (?:name|uses):/)[0];
}

describe("EVA Asaas go-live release", () => {
  it("selects only the inbox worker plus the application, with no migration", () => {
    const manifest = JSON.parse(readFileSync(manifestPath, "utf8"));
    expect(Object.keys(manifest.domains)).toEqual([scope]);
    expect(manifest.domains[scope].edgeFunctions).toEqual(functions);
    expect(manifest.domains[scope].migrationsPrefix).toEqual([]);
    expect(manifest.domains[scope].application).toBe(true);
    expect(manifest.humanAuthorization.scope.migrations).toEqual([]);
    expect(manifest.humanAuthorization.scope.edgeFunctions).toEqual(functions);
    expect(manifest.externalEffects).toBe(false);
    expect(manifest.productionMutationAuthorized).toBe(false);
    expect(manifest.applyPolicy.pruningRemoteFunctionsForbidden).toBe(true);
    expect(manifest.applyPolicy.providerActivationForbidden).toBe(true);
    expect(workflow).toContain(`          - ${scope}\n`);
    expect(workflow).toContain(`            ${scope}) ;;\n`);
    expect(step("Select isolated EVA Asaas go-live manifest")).toContain(
      `BACKEND_MANIFEST=${manifestPath}`,
    );
  });

  it("keeps the worker packaged once, by finance_controls", ({ skip }) => {
    skip(skipWithoutBash());
    const backend = JSON.parse(readFileSync(packagePath, "utf8"));
    expect(backend.domains[scope].edgeFunctions).toEqual([]);
    expect(backend.domains[scope].migrationsPrefix).toEqual([]);
    const owners = Object.entries(
      backend.domains as Record<string, { edgeFunctions?: string[] }>,
    ).filter(([, domain]) => domain.edgeFunctions?.includes(functions[0]));
    expect(owners.map(([name]) => name)).toEqual(["finance_controls"]);
  });

  it.each(["valid", ...mustBeTrue, ...mustBeFalse])(
    "executes the strict workflow gate for %s",
    (flag) => {
      const guard = step("Require exact EVA Asaas go-live scope");
      expect(guard).toContain(`if: inputs.edge_manifest == '${scope}'`);
      const values: Record<string, string> = Object.fromEntries([
        ...mustBeFalse.map((name) => [name, "false"]),
        ...mustBeTrue.map((name) => [name, "true"]),
      ]);
      if (flag !== "valid") values[flag] = values[flag] === "true" ? "false" : "true";
      const script = guard
        .split("        run: |\n")[1]
        .split("\n")
        .map((line) => line.replace(/^ {10}/, ""))
        .join("\n")
        .replace(/\$\{\{ inputs\.([a-z_]+) \}\}/g, (_match, name) => values[name] ?? "");
      const result = spawnSync("bash", ["-c", script], { encoding: "utf8", timeout: 5000 });
      expect(result.error).toBeUndefined();
      expect(result.status === 0).toBe(flag === "valid");
    },
  );

  it("requires completed successful main CI for the exact release SHA", () => {
    const certification = step(
      "Require terminal successful main certification for EVA Asaas go-live",
    );
    expect(certification).toContain(`if: inputs.edge_manifest == '${scope}'`);
    expect(certification).toContain('-f head_sha="$RELEASE_SHA" -f branch=main -f event=push');
    expect(certification).toContain(
      '.head_sha == $sha and .status == "completed" and .conclusion == "success"',
    );
  });
});
