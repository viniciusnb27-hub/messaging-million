import { describe, expect, it } from "vitest";
import {
  buildShadowWorkflowSimulation,
  parseShadowWorkflowDefinition,
  summarizeShadowWorkflowDiff,
} from "@/lib/eva/workflow-shadow";

describe("Workflow Studio Shadow definition", () => {
  it("accepts only read/propose-oriented, bounded workflow steps", () => {
    const parsed = parseShadowWorkflowDefinition(
      JSON.stringify({
        steps: [
          { id: "load_context", kind: "read" },
          { id: "suggest_handoff", kind: "handoff_proposal" },
        ],
      }),
    );

    expect(parsed).toMatchObject({ ok: true });
    if (!parsed.ok) return;
    const simulation = buildShadowWorkflowSimulation(parsed.definition);
    expect(simulation).toMatchObject({ mode: "SHADOW", externalEffects: false });
    expect(simulation.steps).toHaveLength(2);
    expect(simulation.steps.every((step) => step.expectedOutcome === "observed_only")).toBe(true);
  });

  it("rejects duplicate or effectful workflow vocabulary", () => {
    expect(
      parseShadowWorkflowDefinition(JSON.stringify({ steps: [{ id: "send", kind: "dispatch" }] })),
    ).toMatchObject({ ok: false });
    expect(
      parseShadowWorkflowDefinition(
        JSON.stringify({
          steps: [
            { id: "duplicate", kind: "read" },
            { id: "duplicate", kind: "propose" },
          ],
        }),
      ),
    ).toMatchObject({ ok: false });
  });

  it("returns a read-only diff instead of mutating a published version", () => {
    const next = parseShadowWorkflowDefinition(
      JSON.stringify({
        steps: [
          { id: "load_context", kind: "read" },
          { id: "classify_intent", kind: "classify" },
        ],
      }),
    );
    if (!next.ok) throw new Error(next.error);

    expect(
      summarizeShadowWorkflowDiff(
        { steps: [{ id: "load_context", kind: "read" }] },
        next.definition,
      ),
    ).toEqual({
      added: ["classify_intent"],
      removed: [],
      changed: [],
      externalEffects: false,
    });
  });
});
