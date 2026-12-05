// @vitest-environment node
import { describe, expect, it } from "vitest";
import { spawnSync } from "node:child_process";
import { existsSync, readdirSync, readFileSync, statSync } from "node:fs";
import path from "node:path";

const manifestPath = "docs/eden/specs/eva-edge-reimplantacao-release-20261020.json";
const packagePath = "docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json";
const workflow = readFileSync(".github/workflows/deploy-production.yml", "utf8");
const scope = "eva_edge_reimplantacao_20261020";
// Publishing these would replace production with a 410 (see the Edge baseline release).
const retired = [
  "agent-runtime-diagnostics",
  "clinic-test-connection",
  "mobmedical-probe",
  "uazapi-get-instance-token",
  "commission-financial",
  "blast-start",
  "advanced-agent-report",
  "eva-voice-library-render",
];
// Owned by pending migration scopes: they must ship with their migrations.
const pendingMigrationScopes = ["automind-warmup", "warmup-engine", "chip-pipeline"];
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

function closure(entry: string): string[] {
  const seen = new Set<string>();
  const stack = [entry];
  while (stack.length) {
    const file = stack.pop()!;
    if (seen.has(file)) continue;
    seen.add(file);
    const source = readFileSync(file, "utf8");
    for (const match of source.matchAll(/(?:import|export)[^'"]*?from\s*['"](\.[^'"]+)['"]/g)) {
      const base = path.resolve(path.dirname(file), match[1]);
      const resolved = [base, `${base}.ts`, path.join(base, "index.ts")].find(
        (candidate) => existsSync(candidate) && statSync(candidate).isFile(),
      );
      if (resolved) stack.push(resolved);
    }
  }
  return [...seen];
}

const manifest = JSON.parse(readFileSync(manifestPath, "utf8"));
const functions: string[] = manifest.domains[scope].edgeFunctions;

describe("Edge republication Edge-only release", () => {
  it("lists live repo Functions only, with no migration or app", () => {
    const inventory = {
      ...JSON.parse(readFileSync("supabase/functions/inventory.json", "utf8")).functions,
      ...JSON.parse(readFileSync("supabase/functions/inventory.extensions.json", "utf8")).functions,
    };
    expect(Object.keys(manifest.domains)).toEqual([scope]);
    expect(functions.length).toBe(39);
    expect([...functions].sort()).toEqual(functions);
    expect(new Set(functions).size).toBe(functions.length);
    for (const name of functions) {
      expect(existsSync(`supabase/functions/${name}/index.ts`)).toBe(true);
      expect(inventory[name]).toBeDefined();
      expect(retired).not.toContain(name);
      expect(pendingMigrationScopes).not.toContain(name);
    }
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
    expect(step("Select isolated Edge republication manifest")).toContain(
      `BACKEND_MANIFEST=${manifestPath}`,
    );
  });

  it("never republishes a Function that still reads schema private through supabase-js", () => {
    for (const name of functions) {
      const files = closure(path.resolve(`supabase/functions/${name}/index.ts`));
      for (const file of files) {
        expect(readFileSync(file, "utf8"), `${name}: ${file}`).not.toContain('.schema("private")');
      }
    }
  });

  it("adds no package domain, so every Function keeps exactly one owner", () => {
    const backend = JSON.parse(readFileSync(packagePath, "utf8"));
    expect(backend.domains[scope]).toBeUndefined();
    const owners = new Map<string, number>();
    for (const domain of Object.values(
      backend.domains as Record<string, { edgeFunctions?: string[] }>,
    ))
      for (const name of domain.edgeFunctions ?? []) owners.set(name, (owners.get(name) ?? 0) + 1);
    for (const count of owners.values()) expect(count).toBe(1);
    const repoFunctions = readdirSync("supabase/functions").filter((name) =>
      existsSync(`supabase/functions/${name}/index.ts`),
    );
    for (const name of functions) expect(repoFunctions).toContain(name);
  });

  it.each(["valid", "deploy_edge_functions", ...mutationFlags])(
    "executes the strict workflow gate for %s",
    (flag) => {
      const guard = step("Require exact Edge-only scope for the Edge republication");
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
      "Require terminal successful main certification for Edge republication",
    );
    expect(certification).toContain(`if: inputs.edge_manifest == '${scope}'`);
    expect(certification).toContain('-f head_sha="$RELEASE_SHA" -f branch=main -f event=push');
    expect(certification).toContain(
      '.head_sha == $sha and .status == "completed" and .conclusion == "success"',
    );
  });
});
