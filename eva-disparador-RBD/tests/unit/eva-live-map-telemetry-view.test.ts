import { describe, expect, it } from "vitest";

import {
  projectTelemetryForLiveMap,
  ringForComponent,
  sanitizeLiveMapAttributes,
} from "../../src/lib/eva/live-map/telemetry-view";

describe("EVA Live Map telemetry read model", () => {
  it.each([
    ["channel.whatsapp.evolution", "PERCEPTION"],
    ["eden.knowledge", "CONTEXT"],
    ["ai.llm.private", "REASONING"],
    ["eva.core", "DECISION"],
    ["queue.agent_messages", "ACTION"],
    ["product.mobimedical", "UNKNOWN"],
  ] as const)("places %s in the %s ring", (componentId, expectedRing) => {
    expect(ringForComponent(componentId)).toBe(expectedRing);
  });

  it("keeps only bounded allowlisted metadata", () => {
    expect(
      sanitizeLiveMapAttributes({
        queue_name: "agent_message_jobs",
        retry_count: 2,
        provider: "evolution",
        recipient: "+5511999999999",
        message_body: "conteudo privado",
        authorization: "Bearer secret",
        nested_payload: { content: "private" },
        reason_code: "x".repeat(200),
      }),
    ).toEqual({
      queue_name: "agent_message_jobs",
      retry_count: 2,
      provider: "evolution",
      reason_code: "x".repeat(160),
    });
  });

  it("projects an event without making invalid latency look healthy", () => {
    expect(
      projectTelemetryForLiveMap({
        traceId: "trace-123",
        componentId: "worker.agent_messages",
        eventName: "job.claimed",
        occurredAt: "2026-08-31T12:00:00.000Z",
        outcome: "PENDING",
        durationMs: -5,
        attributes: { job_type: "agent_reply", contact_name: "Pessoa" },
      }),
    ).toEqual({
      traceId: "trace-123",
      componentId: "worker.agent_messages",
      eventName: "job.claimed",
      occurredAt: "2026-08-31T12:00:00.000Z",
      ring: "DECISION",
      outcome: "PENDING",
      durationMs: null,
      attributes: { job_type: "agent_reply" },
    });
  });
});
