import type { AgentId, OrchestratorInput, OrchestratorTrace, ToolName, TraceEvent } from "./types";

const REDACTED_KEY =
  /(authorization|cookie|password|secret|token|api[_-]?key|phone|cpf|email|content|body|message|media)/i;
const EMAIL = /\b[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}\b/gi;
const LONG_DIGITS = /\b\d{10,14}\b/g;
const redactString = (value: string) =>
  value.replace(EMAIL, "[email_redacted]").replace(LONG_DIGITS, "[digits_redacted]").slice(0, 500);
export const redactTraceValue = (value: unknown, key = ""): unknown => {
  if (REDACTED_KEY.test(key)) return "[redacted]";
  if (typeof value === "string") return redactString(value);
  if (typeof value === "number" || typeof value === "boolean" || value === null) return value;
  if (Array.isArray(value)) return value.slice(0, 50).map((entry) => redactTraceValue(entry));
  if (value && typeof value === "object")
    return Object.fromEntries(
      Object.entries(value as Record<string, unknown>).map(([entryKey, entryValue]) => [
        entryKey,
        redactTraceValue(entryValue, entryKey),
      ]),
    );
  return "[omitted]";
};
export const createTrace = (
  traceId: string,
  input: OrchestratorInput,
  now = new Date(),
): OrchestratorTrace => ({
  traceId,
  conversationId: input.conversationId,
  tenantId: input.tenantId,
  mode: input.mode,
  startedAt: now.toISOString(),
  completedAt: null,
  events: [],
});
export const appendTraceEvent = (
  trace: OrchestratorTrace,
  event: {
    type: string;
    at?: string;
    agentId?: AgentId;
    policyId?: string;
    tool?: ToolName;
    status?: string;
    details?: Record<string, unknown>;
  },
): OrchestratorTrace => {
  const traceEvent: TraceEvent = {
    at: event.at ?? new Date().toISOString(),
    type: event.type,
    ...(event.agentId ? { agentId: event.agentId } : {}),
    ...(event.policyId ? { policyId: event.policyId } : {}),
    ...(event.tool ? { tool: event.tool } : {}),
    ...(event.status ? { status: event.status } : {}),
    details: (redactTraceValue(event.details ?? {}) as Record<string, unknown>) ?? {},
  };
  return { ...trace, events: [...trace.events, traceEvent] };
};
export const completeTrace = (trace: OrchestratorTrace, now = new Date()): OrchestratorTrace => ({
  ...trace,
  completedAt: now.toISOString(),
});
export const traceSummary = (trace: OrchestratorTrace): Record<string, unknown> => ({
  traceId: trace.traceId,
  mode: trace.mode,
  eventCount: trace.events.length,
  agents: [...new Set(trace.events.flatMap((e) => (e.agentId ? [e.agentId] : [])))],
  policies: [...new Set(trace.events.flatMap((e) => (e.policyId ? [e.policyId] : [])))],
  tools: [...new Set(trace.events.flatMap((e) => (e.tool ? [e.tool] : [])))],
  completed: trace.completedAt !== null,
});
