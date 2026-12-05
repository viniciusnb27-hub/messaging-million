import { readFileSync, existsSync } from "node:fs";
import { createHash } from "node:crypto";
import { describe, expect, it } from "vitest";

const read = (name: string) => readFileSync(name, "utf8");
const manifestPath = "docs/eden/specs/eva-final-closure-edge-release-20260906.json";
const manifest = JSON.parse(read(manifestPath));
const backend = JSON.parse(
  read("docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json"),
);

describe("closure promotion is a bounded, non-activating release", () => {
  it("limits the patient origin repair to the three clinical endpoints without activation", () => {
    const path = "docs/eden/specs/eva-patient-clinic-cors-edge-release-20260922.json";
    const clinical = JSON.parse(read(path));
    expect(clinical.domains.patient_clinic_cors_20260922.edgeFunctions).toEqual([
      "eva-clinic-catalog",
      "eva-clinic-emergency-session",
      "eva-clinic-appointment",
    ]);
    expect(clinical.domains.patient_clinic_cors_20260922.migrationsPrefix).toBeUndefined();
    expect(clinical.externalEffects).toBe(false);
    expect(clinical.productionMutationAuthorized).toBe(false);
    expect(clinical.applyPolicy.providerActivationForbidden).toBe(true);
    expect(clinical.applyPolicy.pruningRemoteFunctionsForbidden).toBe(true);
    const workflow = read(".github/workflows/deploy-production.yml");
    expect(workflow).toContain("if: inputs.edge_manifest == 'patient_clinic_cors_20260922'");
    expect(workflow).toContain(`BACKEND_MANIFEST=${path}`);
    const config = read("supabase/config.toml");
    for (const name of clinical.domains.patient_clinic_cors_20260922.edgeFunctions) {
      expect(config).toContain(`[functions.${name}]\nverify_jwt = true`);
      expect(read(`supabase/functions/${name}/index.ts`)).toContain("await requireUser(request)");
    }
  });
  it("publishes the patient return guard to every consumer through a dedicated non-activating release manifest", () => {
    const path = "docs/eden/specs/eva-patient-clinic-return-edge-release-20260926.json";
    const clinical = JSON.parse(read(path));
    expect(clinical.domains.patient_clinic_return_20260926.edgeFunctions).toEqual([
      "eva-clinic-emergency-session",
      "eva-clinic-readiness",
      "process-message",
    ]);
    expect(clinical.domains.patient_clinic_return_20260926.migrationsPrefix).toBeUndefined();
    expect(clinical.externalEffects).toBe(false);
    expect(clinical.productionMutationAuthorized).toBe(false);
    expect(clinical.applyPolicy.providerActivationForbidden).toBe(true);
    expect(clinical.applyPolicy.pruningRemoteFunctionsForbidden).toBe(true);
    const workflow = read(".github/workflows/deploy-production.yml");
    expect(workflow).toContain("patient_clinic_return_20260926");
    expect(workflow).toContain(`BACKEND_MANIFEST=${path}`);
    expect(workflow).toContain("Require Edge-only scope for the P.A. patient return fix");
    expect(workflow).toContain('test "$APPLY_MIGRATIONS" = false');
    expect(workflow).toContain('test "$DEPLOY_EDGE_FUNCTIONS" = true');
    expect(workflow).toContain('test "$DEPLOY_APPLICATION" = false');
    expect(workflow).toContain('test "$MUTATE_RUNTIME_ENVIRONMENT" = false');
    expect(workflow).toContain('test "$ROTATE_SCHEDULER_SECRET" = false');
    for (const name of clinical.domains.patient_clinic_return_20260926.edgeFunctions) {
      expect(existsSync(`supabase/functions/${name}/index.ts`)).toBe(true);
    }
    for (const name of ["eva-clinic-emergency-session", "eva-clinic-readiness"]) {
      expect(read(`supabase/config.toml`)).toContain(`[functions.${name}]\nverify_jwt = true`);
      expect(read(`supabase/functions/${name}/index.ts`)).toContain("await requireUser(request)");
    }
  });
  it("registers the joint release in the global coverage catalog without expanding its narrow deploy manifest", () => {
    const joint = JSON.parse(
      read("docs/eden/specs/eva-mobimedical-sale-access-edge-release-20260908.json"),
    );
    const domains = Object.values(backend.domains) as Array<{
      migrationsPrefix?: string[];
      edgeFunctions?: string[];
    }>;
    const prefixes = domains.flatMap((domain) => domain.migrationsPrefix ?? []);
    const functions = domains.flatMap((domain) => domain.edgeFunctions ?? []);
    expect(new Set(prefixes).size).toBe(prefixes.length);
    expect(new Set(functions).size).toBe(functions.length);
    expect(joint.migrations).toHaveLength(10);
    for (const migration of joint.migrations) {
      const prefix = migration.path.match(/\/(\d{14})_/)[1];
      expect(prefixes).toContain(prefix);
      expect(createHash("sha256").update(read(migration.path)).digest("hex")).toBe(
        migration.sha256,
      );
    }
    const narrow = Object.values(joint.domains).flatMap(
      (domain: unknown) => (domain as { edgeFunctions: string[] }).edgeFunctions,
    );
    expect(narrow).toHaveLength(7);
    for (const name of narrow) expect(functions).toContain(name);
    expect(joint.externalEffects).toBe(false);
    expect(joint.productionMutationAuthorized).toBe(false);
    expect(joint.excludedProducts).toContain("MOBIPEDIDOS");
  });
  it("includes every transitive shared-code consumer without unrelated functions", () => {
    expect(manifest.domains.closure_shared_consumers.edgeFunctions).toEqual([
      "appointment-reminders-cron",
      "asaas-balance-read",
      "asaas-webhook",
      "blast-processor",
      "email-delivery-worker",
      "eva-finance-asaas-correlation",
      "evolution-webhook",
      "followup-cron",
      "process-message",
      "send-media",
      "send-message",
      "transfer-on-pause",
      "uazapi-webhook",
    ]);
    for (const name of manifest.domains.closure_shared_consumers.edgeFunctions) {
      expect(existsSync(`supabase/functions/${name}/index.ts`)).toBe(true);
    }
    expect(manifest.externalEffects).toBe(false);
    expect(manifest.productionMutationAuthorized).toBe(false);
    expect(manifest.applyPolicy.providerActivationForbidden).toBe(true);
    expect(manifest.applyPolicy.pruningRemoteFunctionsForbidden).toBe(true);
  });

  it("catalogues exactly the four forward migrations and preserves unique Edge ownership", () => {
    expect(backend.domains.final_closure_20260906.migrationsPrefix).toEqual([
      "20260906161624",
      "20260906161626",
      "20260906161627",
      "20260906173514",
    ]);
    const all = Object.values(backend.domains).flatMap(
      (entry: unknown) => (entry as { edgeFunctions?: string[] }).edgeFunctions || [],
    );
    expect(new Set(all).size).toBe(all.length);
    for (const name of manifest.domains.closure_shared_consumers.edgeFunctions)
      expect(all).toContain(name);
  });

  it("requires explicit manifest selection and leaves production mutation toggles off by default", () => {
    const workflow = read(".github/workflows/deploy-production.yml");
    expect(workflow).toContain("closure_20260906");
    expect(workflow).toContain(manifestPath);
    expect(workflow).toContain(
      "pr156_full|gov_integrations|closure_20260906|voice_reset_20260906|single_org_dispatch_20260907|commercial_readiness_20260908|mobimedical_plans_20260908|joint_sale_access_20260908|patient_first_access_20260915|patient_account_lookup_20260921) ;;",
    );
    expect(workflow).toContain("joint_sale_access_20260908");
    expect(workflow).toContain("eva-mobimedical-sale-access-edge-release-20260908.json");
    expect(workflow).toContain("default: pr156_full");
    expect(workflow).toContain("external_effects_default=false");
    expect(
      read("supabase/migrations/20260906173514_eva_whatsapp_global_dispatch_prepared.sql"),
    ).toContain("values (true, false)");
  });
});
