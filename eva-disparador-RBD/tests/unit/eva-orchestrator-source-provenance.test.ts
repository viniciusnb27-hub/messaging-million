import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

import {
  EVA_RELEASE_SOURCE_SHA_ENV,
  resolveReleaseSourceSha,
} from "../../supabase/functions/_shared/release-source-provenance.ts";

describe("orchestrator shadow source provenance", () => {
  it("accepts only a deployment-owned immutable release SHA", () => {
    expect(EVA_RELEASE_SOURCE_SHA_ENV).toBe("EVA_RELEASE_SHA");
    expect(resolveReleaseSourceSha("a".repeat(40))).toBe("a".repeat(40));
    expect(resolveReleaseSourceSha("A".repeat(40))).toBeNull();
    expect(resolveReleaseSourceSha("a".repeat(39))).toBeNull();
    expect(resolveReleaseSourceSha(undefined)).toBeNull();
    expect(resolveReleaseSourceSha("main")).toBeNull();
  });

  it("does not persist a shadow trace or claim verified provenance when runtime source is unresolved", () => {
    const worker = readFileSync("supabase/functions/process-message-worker/index.ts", "utf8");

    expect(worker).toContain("resolveRuntimeReleaseSourceSha");
    expect(worker).toContain("process_message_worker_orchestrator_shadow_provenance_unresolved");
    expect(worker).toContain('source_provenance: "unresolved"');
    expect(worker).toContain("source_sha: sourceSha");
    expect(worker).not.toContain("ORCHESTRATOR_SOURCE_SHA");
    expect(worker).not.toContain("056a1f39a0c577c2a337a52e59588c85bb2d0245");
  });
});
