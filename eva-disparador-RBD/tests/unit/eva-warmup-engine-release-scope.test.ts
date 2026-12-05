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

const scope = "eva_warmup_engine_20261020";
const manifestPath = "docs/eden/specs/eva-warmup-engine-release-20261020.json";
const migration = "20261020000200_eva_warmup_engine.sql";
const functions = ["warmup-engine", "uazapi-webhook", "evolution-webhook"];

describe("warm-up engine release", () => {
  it("is one migration, three Edge Functions and the application", () => {
    const release = JSON.parse(read(manifestPath));
    expect(release.humanAuthorization.scope.migrations).toEqual([migration]);
    expect(release.humanAuthorization.scope.edgeFunctions).toEqual(functions);
    expect(release.domains[scope]).toMatchObject({
      migrationsPrefix: ["20261020000200"],
      edgeFunctions: functions,
      application: true,
    });
    expect(release.productionMutationAuthorized).toBe(false);
    expect(release.applyPolicy.customerMessagesNotIncluded).toBe(true);
    expect(read("docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json")).toContain(
      `"${scope}"`,
    );
    expect(fs.existsSync(path.join(root, "supabase/migrations", migration))).toBe(true);
    for (const fn of functions)
      expect(fs.existsSync(path.join(root, "supabase/functions", fn, "index.ts")), fn).toBe(true);
  });

  it("is guarded in the production workflow", () => {
    const workflow = read(".github/workflows/deploy-production.yml");
    expect(workflow).toContain(`- ${scope}`);
    expect(workflow).toContain(`${scope}) ;;`);
    expect(workflow).toContain(`inputs.edge_manifest == '${scope}' && '${scope}'`);
    expect(step(workflow, "Select isolated warm-up engine manifest")).toContain(manifestPath);
    const guard = step(workflow, "Require exact warm-up engine release scope");
    expect(guard).toContain(`if: inputs.edge_manifest == '${scope}'`);
    expect(guard).toContain('test "${{ inputs.deploy_application }}" = true');
    expect(guard).toContain('test "${{ inputs.mutate_runtime_environment }}" = false');
    expect(
      step(workflow, "Require terminal successful main certification for warm-up engine"),
    ).toContain("eva-warmup-engine-main-certification.json");
  });

  it("registers the Edge Function with handler-verified auth and in the inventory", () => {
    expect(read("supabase/config.toml")).toMatch(
      /\[functions\.warmup-engine]\s*\r?\nverify_jwt = false/,
    );
    const inventory = JSON.parse(read("supabase/functions/inventory.json"));
    expect(inventory.functions["warmup-engine"].auth_mode).toBe("handler_verified_user_jwt");
    expect(read("supabase/functions/warmup-engine/index.ts")).toContain("requireUser(request)");
  });
});
