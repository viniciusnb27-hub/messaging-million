// @vitest-environment node
import { describe, expect, it } from "vitest";
import { spawnSync } from "node:child_process";
import { readFileSync } from "node:fs";

const manifestPath = "docs/eden/specs/eva-seguranca-logs-uazapi-release-20261020.json";
const packagePath = "docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json";
const workflow = readFileSync(".github/workflows/deploy-production.yml", "utf8");
const scope = "eva_seguranca_logs_uazapi_20261020";
const functions = ["uazapi-webhook"];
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
const source = (name: string) => readFileSync(`supabase/functions/${name}/index.ts`, "utf8");

function step(name: string) {
  const body = workflow.split(`      - name: ${name}\n`)[1];
  expect(body).toBeDefined();
  return body.split(/\n {6}- (?:name|uses):/)[0];
}

describe("EVA security audit UAZAPI webhook log release", () => {
  it("selects only uazapi-webhook, with no migration or app", () => {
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
    expect(step("Select isolated EVA security audit UAZAPI webhook log manifest")).toContain(
      `BACKEND_MANIFEST=${manifestPath}`,
    );
  });

  it("packages every Function exactly once", () => {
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
      const guard = step(
        "Require exact Edge-only scope for the EVA security audit UAZAPI webhook log",
      );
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
      "Require terminal successful main certification for EVA security audit UAZAPI webhook log",
    );
    expect(certification).toContain(`if: inputs.edge_manifest == '${scope}'`);
    expect(certification).toContain('-f head_sha="$RELEASE_SHA" -f branch=main -f event=push');
    expect(certification).toContain(
      '.head_sha == $sha and .status == "completed" and .conclusion == "success"',
    );
  });
});

describe("UAZAPI webhook log redaction", () => {
  it("logs only whether an instance was named, never its token or phone", () => {
    const code = source("uazapi-webhook");
    const received = code.split('logEvent("uazapi_webhook_received", {')[1].split("});")[0];
    expect(received).toContain("instance_identified: Boolean(instanceName)");
    expect(received).not.toContain("instance_name");
    expect(received).not.toMatch(/instanceName\s*\|\|/);
  });
});
