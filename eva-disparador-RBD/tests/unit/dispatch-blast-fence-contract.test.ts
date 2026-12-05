import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const fencedHandler = readFileSync(
  "workers/eva-queue/src/handlers/fenced-blast-contact.ts",
  "utf8",
);
const registry = readFileSync("workers/eva-queue/src/handlers/index.ts", "utf8");
const legacyGuard = readFileSync(
  "docs/codex/sql-candidates/v11_db2_legacy_claim_guard.sql",
  "utf8",
);

describe("blast dispatch authority boundary", () => {
  it("validates company-scoped consumer generation before delegating a blast job", () => {
    expect(fencedHandler).toContain('"eva_dispatch_assert_authority"');
    expect(fencedHandler).toContain('p_channel: "whatsapp"');
    expect(fencedHandler).toContain("p_consumer_key: input.dispatchAuthority.consumerKey");
    expect(fencedHandler).toContain("p_generation: input.dispatchAuthority.generation");
  });

  it("uses the fenced handler as the queue registry authority", () => {
    expect(registry).toContain("createFencedBlastContactHandler");
    expect(registry).not.toContain('import { createBlastContactHandler } from "./blast-contact"');
  });

  it("keeps legacy and queue-kernel campaigns mutually exclusive", () => {
    expect(legacyGuard).toContain("or campaign_row.queue_kernel_enabled");
    expect(legacyGuard).toContain("and not campaign.queue_kernel_enabled");
  });
});
