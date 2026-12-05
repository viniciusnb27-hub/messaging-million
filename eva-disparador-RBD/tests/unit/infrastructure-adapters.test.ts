import { describe, expect, it } from "vitest";
import { INFRA_DEMO_NODES } from "@/lib/eva/infrastructure/fixtures";
import { buildInfraControlSnapshot, worstInfraState } from "@/lib/eva/infrastructure/adapters";

describe("infrastructure adapter boundary", () => {
  it("builds a local snapshot with an unprobed EVA to LLM link", () => {
    const snapshot = buildInfraControlSnapshot({
      observations: INFRA_DEMO_NODES,
      nowMs: Date.parse("2026-08-30T12:00:30.000Z"),
    });
    expect(snapshot.source).toBe("LOCAL_DEMO");
    expect(snapshot.evaToLlm).toMatchObject({
      state: "UNKNOWN",
      reason: "NOT_PROBED",
      externalEffects: false,
    });
    expect(snapshot.nodes).toHaveLength(2);
  });

  it("allows a private read-only link result without enabling effects", () => {
    const snapshot = buildInfraControlSnapshot({
      observations: INFRA_DEMO_NODES,
      source: "PRIVATE_READ_ONLY",
      evaToLlm: { state: "HEALTHY", reason: "PROBE_OK", latencyMs: 24 },
    });
    expect(snapshot.evaToLlm).toMatchObject({
      state: "HEALTHY",
      latencyMs: 24,
      externalEffects: false,
    });
    expect(snapshot.externalEffects).toBe(false);
  });

  it("prioritizes unavailable over stale and unknown", () => {
    expect(worstInfraState(["HEALTHY", "UNKNOWN", "STALE"])).toBe("STALE");
    expect(worstInfraState(["STALE", "UNAVAILABLE"])).toBe("UNAVAILABLE");
  });
});
