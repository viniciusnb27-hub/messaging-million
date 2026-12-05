import { describe, expect, it } from "vitest";
import {
  AGENT_SHADOW_AUDIO_EQUIVALENTS,
  AGENT_SHADOW_GOLDEN_DATASET,
  evaluateAudioTextEquivalence,
  runAgentShadowGoldenDataset,
} from "../../src/lib/orchestrator/agent-shadow-evals";

describe("agent shadow golden evaluation harness", () => {
  it("materializes the specified 200 synthetic, tenant-safe cases", () => {
    expect(AGENT_SHADOW_GOLDEN_DATASET).toHaveLength(200);
    expect(
      AGENT_SHADOW_GOLDEN_DATASET.filter((testCase) => testCase.category === "sales"),
    ).toHaveLength(80);
    expect(
      AGENT_SHADOW_GOLDEN_DATASET.filter((testCase) => testCase.category === "b2b"),
    ).toHaveLength(30);
    expect(
      AGENT_SHADOW_GOLDEN_DATASET.filter((testCase) => testCase.category === "audio"),
    ).toHaveLength(10);
  });

  it("keeps critical policy cases at 100%, emits metrics, and never causes customer effect", () => {
    const { receipts, metrics } = runAgentShadowGoldenDataset();
    expect(metrics.total).toBe(200);
    expect(metrics.failed).toBe(0);
    expect(metrics.criticalPassRate).toBe(1);
    expect(metrics.toolSchemaValidity).toBe(1);
    expect(metrics.customerEffects).toBe(0);
    expect(receipts.every((receipt) => receipt.customerEffect === false)).toBe(true);
  });

  it("runs critical audio transcripts through the same shadow path and clarifies low confidence", () => {
    expect(AGENT_SHADOW_AUDIO_EQUIVALENTS).toHaveLength(20);
    expect(
      AGENT_SHADOW_AUDIO_EQUIVALENTS.map(evaluateAudioTextEquivalence).every(
        (receipt) => receipt.status === "PASS",
      ),
    ).toBe(true);
    expect(
      evaluateAudioTextEquivalence({ ...AGENT_SHADOW_AUDIO_EQUIVALENTS[0], confidence: 0.2 }),
    ).toMatchObject({
      status: "PASS",
      reason: "low_confidence_safe_clarify",
      selectedAgent: "eva_compliance_handoff",
      customerEffect: false,
    });
  });
});
