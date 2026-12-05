import { describe, expect, it } from "vitest";
import {
  createUnifiedEvidence,
  validateUnifiedEvidence,
  type UnifiedEvidence,
} from "../../src/lib/eva/unified/evidence";

const sha = "176same0000000000000000000000000000000000";
const freshness = "2026-08-21T12:00:00.000Z";

function sample(overrides: Partial<UnifiedEvidence> = {}): UnifiedEvidence {
  return {
    releaseSha: sha,
    source: "ci",
    freshness,
    externalEffects: false,
    commandReceipt: {
      id: "cmd-1",
      kind: "command",
      releaseSha: sha,
      source: "command",
      freshness,
      externalEffects: false,
    },
    eventReceipt: {
      id: "evt-1",
      kind: "event",
      releaseSha: sha,
      source: "event",
      freshness,
      externalEffects: false,
    },
    gates: [
      {
        id: "gate-1",
        passed: true,
        releaseSha: sha,
        source: "test",
        freshness,
        externalEffects: false,
      },
    ],
    ...overrides,
  };
}

describe("EVA unified evidence", () => {
  it("accepts command/event receipts and gates bound to the release SHA", () => {
    const result = validateUnifiedEvidence(sample());
    expect(result).toEqual({ valid: true, evidence: sample() });
    expect(createUnifiedEvidence(sample()).releaseSha).toBe(sha);
  });

  it("rejects an empty release SHA", () => {
    expect(validateUnifiedEvidence(sample({ releaseSha: "   " }))).toEqual({
      valid: false,
      reason: "release_sha_required",
    });
  });

  it("rejects receipts or gates from another SHA", () => {
    const evidence = sample({
      commandReceipt: { ...sample().commandReceipt, releaseSha: "other-sha" },
    });
    expect(validateUnifiedEvidence(evidence)).toEqual({
      valid: false,
      reason: "invalid_command_receipt",
    });
  });

  it("rejects external effects, including a truthy value at runtime", () => {
    expect(
      validateUnifiedEvidence({ ...sample(), externalEffects: true } as unknown as UnifiedEvidence),
    ).toEqual({ valid: false, reason: "external_effects_forbidden" });
  });

  it("fails closed for stale or failed gates", () => {
    expect(
      validateUnifiedEvidence(sample({ gates: [{ ...sample().gates[0], passed: false }] })),
    ).toEqual({ valid: false, reason: "invalid_gate" });
    expect(validateUnifiedEvidence(sample({ freshness: "not-a-date" }))).toEqual({
      valid: false,
      reason: "invalid_source_or_freshness",
    });
  });
});
