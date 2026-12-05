import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("W2 CRM intelligence SHADOW read-model package", () => {
  it("keeps Customer360, Control Tower and NBA read-only and effect-free", async () => {
    const migration = await readProjectFile(
      "supabase/migrations/20260827233444_w2_crm_customer360_control_tower_shadow_read_models.sql",
    );

    expect(migration).toContain("eva_customer_360_current_moment");
    expect(migration).toContain("eva_crm_control_tower_snapshot");
    expect(migration).toContain("eva_next_best_action_proposals");
    expect(migration).toContain("SHADOW_READ_ONLY");
    expect(migration).toContain("UNKNOWN");
    expect(migration).toContain("UNAVAILABLE");
    expect(migration).toContain("COMMAND_BUS_AND_HUMAN_POLICY_REQUIRED");
    expect(migration).toContain("'externalEffects', false");
    expect(migration).not.toMatch(/insert\s+into\s+public\.eva_action_items/i);
  });

  it("packages W2 and reconciles the exact candidate cardinalities", async () => {
    const manifest = JSON.parse(
      await readProjectFile("docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json"),
    );
    const reconciler = await readProjectFile(
      "scripts/eden/prepare-pr156-ephemeral-migration-reconciliation.mjs",
    );

    expect(manifest.domains.crm_intelligence_shadow_read_models).toMatchObject({
      state: "PACKAGED_NOT_APPLIED",
      migrationsPrefix: ["20260827233444"],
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
