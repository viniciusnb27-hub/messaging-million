import type { SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";

/**
 * Shadow-only telemetry for Edge Functions. Every database call is best effort:
 * an unavailable flag/RPC/table must never delay, reject, retry, or otherwise
 * affect the caller's business workflow.
 */
export type TelemetryInput = {
  supabase: SupabaseClient;
  empresaId?: string | null;
  traceId?: string | null;
  component: string;
  correlationId?: string | null;
};

type SafeAttributes = Record<string, boolean | number | string | null>;
type TelemetryState = "ok" | "error" | "cancelled";
type TelemetrySeverity = "debug" | "info" | "warning" | "error";

export type EvaTelemetrySpan = {
  id: string | null;
  end: (input?: {
    state?: TelemetryState;
    errorCode?: string;
    attributes?: SafeAttributes;
  }) => Promise<void>;
  event: (
    name: string,
    input?: { severity?: TelemetrySeverity; reasonCode?: string; attributes?: SafeAttributes },
  ) => Promise<void>;
};

export type EvaTelemetry = {
  traceId: string;
  enabled: boolean;
  span: (name: string, component?: string) => Promise<EvaTelemetrySpan>;
  event: (
    name: string,
    input?: { severity?: TelemetrySeverity; reasonCode?: string; attributes?: SafeAttributes },
  ) => Promise<void>;
  finish: (input?: {
    state?: TelemetryState;
    errorCode?: string;
    attributes?: SafeAttributes;
  }) => Promise<void>;
};

const TRACE_ID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const SAFE_KEY = /^[a-z][a-z0-9_.-]{0,63}$/;

function newTraceId(): string {
  return crypto.randomUUID();
}

function safeText(value: unknown, max = 96): string | null {
  if (typeof value !== "string") return null;
  const normalized = value.trim().replace(/[\r\n\t]+/g, " ");
  return normalized && normalized.length <= max ? normalized : null;
}

/** Removes nested/raw values so a call site cannot accidentally persist a payload. */
function sanitizeAttributes(value: SafeAttributes | undefined): SafeAttributes {
  const result: SafeAttributes = {};
  if (!value) return result;
  for (const [key, candidate] of Object.entries(value)) {
    if (!SAFE_KEY.test(key)) continue;
    if (typeof candidate === "string") {
      const sanitized = safeText(candidate, 160);
      if (sanitized !== null) result[key] = sanitized;
    } else if (typeof candidate === "number" && Number.isFinite(candidate)) {
      result[key] = candidate;
    } else if (typeof candidate === "boolean" || candidate === null) {
      result[key] = candidate;
    }
  }
  return result;
}

function flagEnabled(value: unknown): boolean {
  const parsed = typeof value === "string" ? JSON.parse(value) : value;
  const record = parsed && typeof parsed === "object" ? (parsed as Record<string, unknown>) : {};
  const flags = Array.isArray(record.flags) ? record.flags : [];
  const candidate = flags.find((flag) => {
    const entry = flag && typeof flag === "object" ? (flag as Record<string, unknown>) : {};
    return entry.flagKey === "eva.telemetry.tracing";
  }) as Record<string, unknown> | undefined;
  const config =
    candidate?.config && typeof candidate.config === "object"
      ? (candidate.config as Record<string, unknown>)
      : {};
  return (
    candidate?.enabled === true && config.mode === "shadow" && config.capture_payloads !== true
  );
}

async function telemetryEnabled(
  supabase: SupabaseClient,
  empresaId: string | null | undefined,
): Promise<boolean> {
  if (!empresaId) return false;
  try {
    const { data, error } = await supabase.rpc("eva_admin_feature_flag_status", {
      p_empresa_id: empresaId,
    });
    return !error && flagEnabled(data);
  } catch {
    return false;
  }
}

function noopSpan(): EvaTelemetrySpan {
  return { id: null, end: async () => {}, event: async () => {} };
}

/**
 * Use as `const telemetry = await createTelemetry(...)`. It is deliberately
 * async only to fail closed on the persisted feature-flag decision; all later
 * methods swallow failures and never alter the business result.
 */
export async function createTelemetry(input: TelemetryInput): Promise<EvaTelemetry> {
  const traceId = input.traceId && TRACE_ID.test(input.traceId) ? input.traceId : newTraceId();
  const enabled = await telemetryEnabled(input.supabase, input.empresaId);
  const startedAt = Date.now();
  const component = safeText(input.component, 128) ?? "eva.core";
  const componentIds = new Map<string, string | null>();

  const write = async (relation: string, row: Record<string, unknown>): Promise<void> => {
    if (!enabled) return;
    try {
      await input.supabase.from(relation).insert(row);
    } catch {
      /* fail-open */
    }
  };

  const componentId = async (componentKey: string): Promise<string | null> => {
    if (!enabled) return null;
    if (componentIds.has(componentKey)) return componentIds.get(componentKey) ?? null;
    try {
      const { data, error } = await input.supabase
        .from("eva_live_map_components")
        .select("id")
        .eq("component_key", componentKey)
        .maybeSingle();
      const id = !error && data && typeof data.id === "string" ? data.id : null;
      componentIds.set(componentKey, id);
      return id;
    } catch {
      componentIds.set(componentKey, null);
      return null;
    }
  };
  const rootComponentId = await componentId(component);

  await write("eva_telemetry_traces", {
    id: traceId,
    empresa_id: input.empresaId ?? null,
    correlation_id: safeText(input.correlationId, 160),
    root_component_id: rootComponentId,
    state: "running",
    attributes: { mode: "shadow" },
  });

  const event: EvaTelemetry["event"] = async (name, detail = {}) => {
    const eventName = safeText(name, 128);
    if (!eventName) return;
    await write("eva_telemetry_events", {
      trace_id: traceId,
      component_id: rootComponentId,
      event_name: eventName,
      severity: detail.severity ?? "info",
      reason_code: safeText(detail.reasonCode),
      attributes: sanitizeAttributes(detail.attributes),
    });
  };

  return {
    traceId,
    enabled,
    event,
    span: async (name, spanComponent = component) => {
      if (!enabled) return noopSpan();
      const spanName = safeText(name, 128);
      if (!spanName) return noopSpan();
      const id = newTraceId();
      const spanStartedAt = Date.now();
      const spanComponentId = await componentId(safeText(spanComponent, 128) ?? component);
      await write("eva_telemetry_spans", {
        id,
        trace_id: traceId,
        component_id: spanComponentId,
        span_name: spanName,
        state: "running",
        attributes: { component: safeText(spanComponent, 128) ?? component },
      });
      return {
        id,
        event: async (eventName, detail = {}) => event(eventName, detail),
        end: async (detail = {}) => {
          try {
            await input.supabase
              .from("eva_telemetry_spans")
              .update({
                state: detail.state ?? "ok",
                error_code: safeText(detail.errorCode),
                finished_at: new Date().toISOString(),
                duration_ms: Math.max(0, Date.now() - spanStartedAt),
                attributes: sanitizeAttributes(detail.attributes),
              })
              .eq("id", id);
          } catch {
            /* fail-open */
          }
        },
      };
    },
    finish: async (detail = {}) => {
      try {
        if (!enabled) return;
        await input.supabase
          .from("eva_telemetry_traces")
          .update({
            state: detail.state ?? "ok",
            error_code: safeText(detail.errorCode),
            finished_at: new Date().toISOString(),
            duration_ms: Math.max(0, Date.now() - startedAt),
            attributes: sanitizeAttributes(detail.attributes),
          })
          .eq("id", traceId);
      } catch {
        /* fail-open */
      }
    },
  };
}
