import fs from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";

const root = path.resolve(__dirname, "../..");
const read = (file: string) => fs.readFileSync(path.join(root, file), "utf8");

const scope = "eva_inbound_reset_cutoff_20261020";
const manifestPath = "docs/eden/specs/eva-inbound-reset-cutoff-release-20261020.json";
const migration = "20261020210000_eva_inbound_reset_cutoff.sql";

describe("inbound history reset cutoff release", () => {
  it("is one migration, without application or Edge Functions", () => {
    const release = JSON.parse(read(manifestPath));
    expect(release.humanAuthorization.scope.migrations).toEqual([migration]);
    expect(release.humanAuthorization.scope.application).toBe(false);
    expect(Object.keys(release.domains)).toEqual([scope]);
    expect(release.domains[scope]).toMatchObject({
      migrationsPrefix: ["20261020210000"],
      migrations: [migration],
      edgeFunctions: [],
      application: false,
    });
    expect(release.productionMutationAuthorized).toBe(false);
    expect(release.externalEffects).toBe(false);
    expect(release.applyPolicy.remoteDryRunBeforeApplyRequired).toBe(true);
    expect(release.applyPolicy.edgeFunctionMutationForbidden).toBe(true);
    expect(fs.existsSync(path.join(root, "supabase/migrations", migration))).toBe(true);
    const backend = JSON.parse(
      read("docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json"),
    );
    expect(backend.domains[scope].migrationsPrefix).toEqual(["20261020210000"]);
    expect(backend.domains[scope].edgeFunctions).toEqual([]);
  });

  it("only patches the campaign-reply fragment of the inbound resolver", () => {
    const sql = read(`supabase/migrations/${migration}`)
      .split("\n")
      .filter((line) => !line.trimStart().startsWith("--"))
      .join("\n");
    expect(sql).toContain(
      "eva_inbound_reset_cutoff_patch_20261020('public.resolve_inbound_route(uuid,text)'",
    );
    expect(sql).toContain("inbound_route_definition_mismatch");
    expect(sql).toContain("inbound_route_security_changed");
    expect(sql).toContain("reset_command.command_type='conversation.history.reset'");
    expect(sql).toContain("reset_command.status='EXECUTED'");
    expect(sql).toContain("reset_command.empresa_id=campaign.empresa_id");
    expect(sql).toContain(
      "drop function private.eva_inbound_reset_cutoff_patch_20261020(regprocedure,text,text);",
    );
    expect(sql).not.toMatch(/\b(insert\s+into|update\s+\w+\.\w+\s+set|delete\s+from|truncate)\b/i);
    expect(sql).not.toMatch(/\bdrop\s+(table|schema|column)\b/i);
    // Only the private one-shot patch helper is created; the resolver keeps its OID.
    expect(sql.match(/create (or replace )?function/g)).toHaveLength(1);
    expect(sql).not.toContain("create or replace function public.resolve_inbound_route");
  });
});
