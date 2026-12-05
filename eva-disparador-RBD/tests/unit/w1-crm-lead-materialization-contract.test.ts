import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("W1 CRM new-event materialization package", () => {
  it("keeps lead materialization explicit, post-cutover and service-role only", async () => {
    const migration = await readProjectFile(
      "supabase/migrations/20260827231500_w1_new_event_crm_lead_materialization.sql",
    );

    expect(migration).toContain("create or replace function public.ensure_crm_lead_for_ai");
    expect(migration).toContain("eva_crm_materialize_lead_for_new_message");
    expect(migration).toContain("only inbound user messages can materialize a CRM lead");
    expect(migration).toContain("message predates CRM lead materialization cutover");
    expect(migration).toContain("pg_advisory_xact_lock");
    expect(migration).toContain("eva.crm_lead_materialization_no_handoff");
    expect(migration).toContain(
      "grant execute on function public.eva_crm_materialize_lead_for_new_message(uuid) to service_role",
    );
    expect(migration).toContain("from public, anon, authenticated");
    expect(migration).not.toMatch(/create\s+trigger[\s\S]*materializ/i);
  });

  it("packages the exact W1 migration and reconciler cardinalities", async () => {
    const manifest = JSON.parse(
      await readProjectFile("docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json"),
    );
    const reconciler = await readProjectFile(
      "scripts/eden/prepare-pr156-ephemeral-migration-reconciliation.mjs",
    );

    expect(manifest.domains.crm_new_event_materialization).toMatchObject({
      state: "PACKAGED_NOT_APPLIED",
      migrationsPrefix: ["20260827231500"],
      externalEffects: false,
    });
    expect(reconciler).toContain(
      'if (!allCandidates.length) fail("NO_GO_PR156_RECONCILE_CANDIDATE_COUNT", "0")',
    );
    expect(reconciler).toContain("NO_GO_PR156_RECONCILE_DUPLICATE_CANDIDATE_VERSION");
    expect(reconciler).toContain(
      "JSON.stringify(marker.candidates) !== JSON.stringify(canonical.candidates)",
    );
    expect(reconciler).toContain(
      "JSON.stringify(recordedCandidates) !== JSON.stringify(markerCandidates)",
    );
    expect(reconciler).toContain("record.totalPr156CandidateCount !== marker.candidates.length");
  });
});
