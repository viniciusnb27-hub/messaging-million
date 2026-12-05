import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

describe("sales shadow routing evidence migration", () => {
  it("persists the fields written by process-message-worker with constrained values", () => {
    const migration = readFileSync(
      "supabase/migrations/20261015060600_eva_sales_shadow_routing_evidence.sql",
      "utf8",
    );
    const worker = readFileSync("supabase/functions/process-message-worker/index.ts", "utf8");
    for (const field of [
      "covered_lives",
      "product_mentions",
      "product_resolution",
      "handoff_receipt_status",
    ]) {
      expect(migration).toContain(field);
      expect(worker).toContain(`${field}: shadowEvidence.`);
    }
    expect(migration).toContain("array['mobimedical', 'freemobi']");
    expect(migration).toContain("'receipt_required'");
  });
});
