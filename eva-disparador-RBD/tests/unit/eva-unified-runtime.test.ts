import { describe, expect, it } from "vitest";
import { evaluateUnifiedRuntime } from "../../src/lib/eva/unified/runtime";
import type { UnifiedEvidence } from "../../src/lib/eva/unified/evidence";

const sha = "176same0000000000000000000000000000000000";
const freshness = "2026-08-21T12:00:00.000Z";
function evidence(overrides: Partial<UnifiedEvidence> = {}): UnifiedEvidence {
  return {
    releaseSha: sha,
    source: "test",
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
const object360 = {
  request: {} as never,
  subject: { id: "client-1", kind: "CLIENT" as const, displayName: "Client" },
  status: "READY" as const,
  readiness: "READY" as const,
  source: "EVA" as const,
  facts: [],
  gaps: [],
};
const edenExplain = {
  request: {} as never,
  answer: "The approved rule applies.",
  ruleIds: ["rule-1"],
  why: "The current policy requires the reviewed control.",
  change: "The control state changed after the recorded event.",
  impact: "The action remains blocked until approval.",
  recommendation: "Review the evidence before proceeding.",
  permittedAction: "Read the report only.",
  approval: "C-Level approval is required for any mutation.",
};
const integration = { integrationId: "crm", mode: "shadow" as const, state: "SHADOW" as const };

describe("unified runtime composition", () => {
  it("composes all read-only contracts into one ready decision", () => {
    const result = evaluateUnifiedRuntime({
      object360,
      edenExplain,
      integration,
      evidence: evidence(),
    });
    expect(result).toMatchObject({
      ready: true,
      reasons: [],
      object360Ready: true,
      edenExplainReady: true,
      integration: { accepted: true, dispatch: "BLOCKED", effect: "NONE" },
      evidence: { valid: true },
    });
  });
  it("fails closed when evidence or Eden is incomplete", () => {
    const result = evaluateUnifiedRuntime({
      object360,
      edenExplain: { request: {} as never },
      integration,
      evidence: evidence({ releaseSha: " " }),
    });
    expect(result.ready).toBe(false);
    expect(result.reasons).toEqual(
      expect.arrayContaining(["KNOWLEDGE_GAP", "release_sha_required"]),
    );
    expect(result.edenExplainReady).toBe(false);
    expect(result.integration.dispatch).toBe("BLOCKED");
  });
  it("never turns an active integration into an executable effect", () => {
    const result = evaluateUnifiedRuntime({
      object360,
      edenExplain,
      integration: { ...integration, state: "ACTIVE" },
      evidence: evidence(),
    });
    expect(result.ready).toBe(false);
    expect(result.integration).toMatchObject({
      accepted: false,
      dispatch: "BLOCKED",
      effect: "NONE",
    });
  });
});
