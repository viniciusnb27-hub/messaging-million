// @vitest-environment node
import { describe, expect, it } from "vitest";
import { spawnSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { skipWithoutBash } from "../host-capabilities";

const manifestPath = "docs/eden/specs/eva-seguranca-edge-authz-release-20261020.json";
const packagePath = "docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json";
const workflow = readFileSync(".github/workflows/deploy-production.yml", "utf8");
const scope = "eva_seguranca_edge_authz_20261020";
const functions = [
  "advanced-agent-report",
  "eva-auth-login",
  "eva-patient-account-lookup",
  "evolution-list-instances",
  "uazapi-list-instances",
];
const newlyPackaged = [
  "advanced-agent-report",
  "evolution-list-instances",
  "uazapi-list-instances",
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
const source = (name: string) => readFileSync(`supabase/functions/${name}/index.ts`, "utf8");

function step(name: string) {
  const body = workflow.split(`      - name: ${name}\n`)[1];
  expect(body).toBeDefined();
  return body.split(/\n {6}- (?:name|uses):/)[0];
}

describe("EVA security audit Edge-only authorization release", () => {
  it("selects only the five fixed Functions, with no migration or app", () => {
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
    expect(step("Select isolated EVA security audit authorization fixes manifest")).toContain(
      `BACKEND_MANIFEST=${manifestPath}`,
    );
  });

  it("packages every Function exactly once", ({ skip }) => {
    skip(skipWithoutBash());
    const backend = JSON.parse(readFileSync(packagePath, "utf8"));
    expect(backend.domains[scope].edgeFunctions).toEqual(newlyPackaged);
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
        "Require exact Edge-only scope for the EVA security audit authorization fixes",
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
      "Require terminal successful main certification for EVA security audit authorization fixes",
    );
    expect(certification).toContain(`if: inputs.edge_manifest == '${scope}'`);
    expect(certification).toContain('-f head_sha="$RELEASE_SHA" -f branch=main -f event=push');
    expect(certification).toContain(
      '.head_sha == $sha and .status == "completed" and .conclusion == "success"',
    );
  });
});

describe("EVA security audit Edge authorization fixes", () => {
  it("advanced-agent-report reads the agent as the caller before using the service client", () => {
    const code = source("advanced-agent-report");
    const agentLookup = code.indexOf('.from("agents")');
    expect(agentLookup).toBeGreaterThan(0);
    expect(code.lastIndexOf("createUserClient(req)", agentLookup)).toBeGreaterThan(0);
    expect(code.slice(code.lastIndexOf("await", agentLookup), agentLookup)).not.toContain("admin");
    expect(code.indexOf('.from("conversations")')).toBeGreaterThan(agentLookup);
  });

  it.each(["uazapi-list-instances", "evolution-list-instances"])(
    "%s lists provider instances only for the Super Admin",
    (name) => {
      const code = source(name);
      expect(code).toContain("await requirePlatformAdmin(req);");
      expect(code).not.toContain("auth.getUser()");
      expect(code.indexOf("requirePlatformAdmin(req)")).toBeLessThan(code.indexOf("Deno.env.get("));
      expect(code).not.toContain("(err as Error).message");
    },
  );

  it("the shared Super Admin check runs the full login checks first", () => {
    const shared = readFileSync("supabase/functions/_shared/request-security.ts", "utf8");
    const helper = shared.split("export async function requirePlatformAdmin")[1].split("\n}\n")[0];
    expect(helper).toContain("await requireUser(request)");
    expect(helper).toContain('.from("user_roles")');
    expect(helper).toContain('row.role === "admin"');
  });

  it.each(["eva-auth-login", "eva-patient-account-lookup"])(
    "%s keys attempt limits on the edge client address, never X-Forwarded-For",
    (name) => {
      const code = source(name);
      expect(code).not.toMatch(/headers\.get\("x-forwarded-for"\)/i);
      expect(code).toContain('request.headers.get("cf-connecting-ip")?.trim() || "unknown"');
    },
  );

  it("staff login also limits failures per account across addresses", () => {
    const code = source("eva-auth-login");
    expect(code).toContain("const accountKey = await digest(`account|${canonicalIdentifier}`);");
    // Revisão 25/10 item 17: o balde da conta não trava o dono vindo de um
    // endereço limpo; recusa só o endereço que já errou nesta conta.
    expect(code).toContain("(pairFailures > 0 && (await failures(accountKey)) >= 30)");
    expect(code).toContain("{ attempt_key: accountKey, successful: false }");
  });
});
