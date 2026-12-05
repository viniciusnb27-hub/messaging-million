/**
 * Read-model utilities for the Live Map. These functions deliberately accept
 * only an allowlisted telemetry projection: neither message content nor
 * provider payloads may enter the visualisation contract.
 */
export type LiveMapRing =
  | "PERCEPTION"
  | "CONTEXT"
  | "REASONING"
  | "DECISION"
  | "ACTION"
  | "UNKNOWN";

export type LiveMapOutcome = "SUCCESS" | "ERROR" | "PENDING" | "UNKNOWN";

export type LiveMapTelemetryInput = {
  traceId: string;
  componentId: string;
  eventName: string;
  occurredAt: string;
  outcome?: LiveMapOutcome;
  durationMs?: number | null;
  attributes?: Record<string, unknown> | null;
};

export type LiveMapTelemetryProjection = {
  traceId: string;
  componentId: string;
  eventName: string;
  occurredAt: string;
  ring: LiveMapRing;
  outcome: LiveMapOutcome;
  durationMs: number | null;
  attributes: Record<string, string | number | boolean>;
};

const SAFE_ATTRIBUTE_KEYS = new Set([
  "component_id",
  "connection_id",
  "environment",
  "error_code",
  "host",
  "job_type",
  "model",
  "operation",
  "provider",
  "queue_name",
  "reason_code",
  "retry_count",
  "service",
]);

const MAX_ATTRIBUTE_VALUE_LENGTH = 160;

export function ringForComponent(componentId: string): LiveMapRing {
  if (
    componentId.startsWith("channel.") ||
    componentId.startsWith("webhook.") ||
    componentId.startsWith("inbound.")
  ) {
    return "PERCEPTION";
  }

  if (componentId.startsWith("eden.") || componentId.startsWith("context.")) {
    return "CONTEXT";
  }

  if (componentId.startsWith("ai.llm.") || componentId.startsWith("ai.mcp.")) {
    return "REASONING";
  }

  if (componentId.startsWith("eva.core") || componentId.startsWith("worker.agent_messages")) {
    return "DECISION";
  }

  if (
    componentId.startsWith("queue.") ||
    componentId.startsWith("worker.") ||
    componentId.startsWith("finance.")
  ) {
    return "ACTION";
  }

  return "UNKNOWN";
}

export function sanitizeLiveMapAttributes(
  attributes: Record<string, unknown> | null | undefined,
): Record<string, string | number | boolean> {
  if (!attributes) return {};

  return Object.entries(attributes).reduce<Record<string, string | number | boolean>>(
    (sanitized, [key, value]) => {
      if (!SAFE_ATTRIBUTE_KEYS.has(key)) return sanitized;
      if (typeof value === "number" || typeof value === "boolean") {
        sanitized[key] = value;
        return sanitized;
      }
      if (typeof value !== "string") return sanitized;

      sanitized[key] = value.slice(0, MAX_ATTRIBUTE_VALUE_LENGTH);
      return sanitized;
    },
    {},
  );
}

export function projectTelemetryForLiveMap(
  input: LiveMapTelemetryInput,
): LiveMapTelemetryProjection {
  return {
    traceId: input.traceId,
    componentId: input.componentId,
    eventName: input.eventName,
    occurredAt: input.occurredAt,
    ring: ringForComponent(input.componentId),
    outcome: input.outcome ?? "UNKNOWN",
    durationMs:
      typeof input.durationMs === "number" &&
      Number.isFinite(input.durationMs) &&
      input.durationMs >= 0
        ? input.durationMs
        : null,
    attributes: sanitizeLiveMapAttributes(input.attributes),
  };
}
