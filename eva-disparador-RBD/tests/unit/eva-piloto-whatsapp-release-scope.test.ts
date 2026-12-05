// @vitest-environment node
import { describe, expect, it } from "vitest";
import { spawnSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { skipWithoutBash } from "../host-capabilities";

const manifestPath = "docs/eden/specs/eva-piloto-whatsapp-release-20261016.json";
const packagePath = "docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json";
const workflow = readFileSync(".github/workflows/deploy-production.yml", "utf8");
const scope = "eva_piloto_whatsapp_20261016";
const functions = [
  "evolution-webhook",
  "process-message",
  "process-message-worker",
  "uazapi-webhook",
];
const mutationFlags = [
  "apply_migrations",
  "preview_migrations",
  "deploy_application",
  "runtime_recreate",
  "mutate_runtime_environment",
  "rotate_scheduler_secret",
  "retire_private_llm",
  "configure_clinic_patient_return",
  "activate_aiqfome_catalog_canary",
  "activate_patient_registration",
];

function step(name: string) {
  const body = workflow.split(`      - name: ${name}\n`)[1];
  expect(body).toBeDefined();
  return body.split(/\n {6}- (?:name|uses):/)[0];
}

describe("EVA WhatsApp pilot Edge-only release", () => {
  it("selects only the four campaign-reply/opt-out Functions, with no migration or app", () => {
    const manifest = JSON.parse(readFileSync(manifestPath, "utf8"));
    expect(Object.keys(manifest.domains)).toEqual([scope]);
    expect(manifest.domains[scope].edgeFunctions).toEqual(functions);
    expect(manifest.domains[scope].migrationsPrefix).toEqual([]);
    expect(manifest.domains[scope].application).toBe(false);
    expect(manifest.humanAuthorization.scope.migrations).toEqual([]);
    expect(manifest.humanAuthorization.scope.edgeFunctions).toEqual(functions);
    expect(manifest.externalEffects).toBe(false);
    expect(manifest.productionMutationAuthorized).toBe(false);
    expect(manifest.applyPolicy.pruningRemoteFunctionsForbidden).toBe(true);
    expect(manifest.applyPolicy.providerActivationForbidden).toBe(true);
    expect(workflow).toContain(`          - ${scope}\n`);
    expect(workflow).toContain(`            ${scope}) ;;\n`);
    expect(step("Select isolated EVA WhatsApp pilot manifest")).toContain(
      `BACKEND_MANIFEST=${manifestPath}`,
    );
  });

  it("keeps the four Functions packaged once, by their earlier domains", ({ skip }) => {
    skip(skipWithoutBash());
    const backend = JSON.parse(readFileSync(packagePath, "utf8"));
    expect(backend.domains[scope].edgeFunctions).toEqual([]);
    expect(backend.domains[scope].migrationsPrefix).toEqual([]);
    for (const name of functions) {
      const owners = Object.entries(backend.domains as Record<string, { edgeFunctions?: string[] }>)
        .filter(([, domain]) => domain.edgeFunctions?.includes(name))
        .map(([domain]) => domain);
      expect(owners).toHaveLength(1);
    }
  });

  it.each(["valid", "deploy_edge_functions", ...mutationFlags])(
    "executes the strict workflow gate for %s",
    (flag) => {
      const guard = step("Require exact Edge-only scope for the EVA WhatsApp pilot");
      expect(guard).toContain(`if: inputs.edge_manifest == '${scope}'`);
      const values: Record<string, string> = Object.fromEntries(
        mutationFlags.map((name) => [name, "false"]),
      );
      values.deploy_edge_functions = "true";
      if (flag !== "valid") values[flag] = flag === "deploy_edge_functions" ? "false" : "true";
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
      "Require terminal successful main certification for EVA WhatsApp pilot",
    );
    expect(certification).toContain(`if: inputs.edge_manifest == '${scope}'`);
    expect(certification).toContain('-f head_sha="$RELEASE_SHA" -f branch=main -f event=push');
    expect(certification).toContain(
      '.head_sha == $sha and .status == "completed" and .conclusion == "success"',
    );
  });
});
