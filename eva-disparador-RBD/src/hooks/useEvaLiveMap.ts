import { useEffect, useMemo } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";
import { evaRpc } from "@/integrations/supabase/rpc";

export type EvaLiveMapHealth = "healthy" | "degraded" | "error" | "unknown";

export type EvaLiveMapComponent = {
  id: string;
  componentKey: string;
  name: string;
  layer: string;
  kind: string;
  runtimeLocation: string | null;
  health: EvaLiveMapHealth;
  latencyMs: number | null;
  lastSeenAt: string | null;
};

export type EvaLiveMapConnection = {
  id: string;
  sourceId: string;
  targetId: string;
  health: EvaLiveMapHealth;
  latencyMs: number | null;
};

export type EvaLiveMapQueue = {
  id: string;
  name: string;
  pending: number;
  processing: number;
  failed: number;
  health: EvaLiveMapHealth;
};

export type EvaLiveMapSpan = {
  id: string;
  name: string;
  componentId: string | null;
  status: "ok" | "error" | "running" | "unknown";
  durationMs: number | null;
  occurredAt: string | null;
};

export type EvaLiveMapTrace = {
  id: string;
  status: "ok" | "error" | "running" | "unknown";
  startedAt: string | null;
  durationMs: number | null;
  spans: EvaLiveMapSpan[];
};

export type EvaLiveMapSnapshot = {
  generatedAt: string | null;
  shadow: boolean;
  components: EvaLiveMapComponent[];
  connections: EvaLiveMapConnection[];
  queues: EvaLiveMapQueue[];
  traces: EvaLiveMapTrace[];
  errors: Array<{ code: string; componentId: string | null; occurredAt: string | null }>;
};

const EMPTY_SNAPSHOT: EvaLiveMapSnapshot = {
  generatedAt: null,
  shadow: true,
  components: [],
  connections: [],
  queues: [],
  traces: [],
  errors: [],
};

const asRecord = (value: unknown): Record<string, unknown> =>
  value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : {};
const asList = (value: unknown): unknown[] => (Array.isArray(value) ? value : []);
const asText = (value: unknown, fallback = ""): string =>
  typeof value === "string" ? value : fallback;
const asNumber = (value: unknown, fallback = 0): number =>
  typeof value === "number" && Number.isFinite(value) ? value : fallback;
const asNullableNumber = (value: unknown): number | null =>
  typeof value === "number" && Number.isFinite(value) ? value : null;

function health(value: unknown): EvaLiveMapHealth {
  return value === "healthy" || value === "degraded" || value === "error" ? value : "unknown";
}

function traceStatus(value: unknown): EvaLiveMapTrace["status"] {
  return value === "ok" || value === "error" || value === "running" ? value : "unknown";
}

/**
 * The browser receives only the explicitly curated RPC read model. Raw events,
 * provider payloads and message bodies are deliberately never queried here.
 */
function parseSnapshot(value: unknown): EvaLiveMapSnapshot {
  const input = asRecord(value);
  return {
    generatedAt: asText(input.generated_at ?? input.generatedAt) || null,
    shadow: input.shadow !== false,
    components: asList(input.components).map((entry) => {
      const item = asRecord(entry);
      return {
        id: asText(item.id ?? item.component_id),
        componentKey: asText(item.component_key ?? item.componentKey),
        name: asText(item.name ?? item.display_name ?? item.component_key, "Componente sem nome"),
        layer: asText(item.layer, "tecnologia"),
        kind: asText(item.kind ?? item.component_kind),
        runtimeLocation: asText(item.runtime_location ?? item.runtimeLocation) || null,
        health: health(item.health ?? item.status ?? item.state),
        latencyMs: asNullableNumber(item.latency_ms ?? item.latencyMs),
        lastSeenAt: asText(item.last_seen_at ?? item.lastSeenAt) || null,
      };
    }),
    connections: asList(input.connections).map((entry) => {
      const item = asRecord(entry);
      return {
        id: asText(item.id, `${asText(item.source_id)}-${asText(item.target_id)}`),
        sourceId: asText(item.source_id ?? item.sourceId ?? item.source_component_id),
        targetId: asText(item.target_id ?? item.targetId ?? item.target_component_id),
        health: health(item.health ?? item.status ?? item.state),
        latencyMs: asNullableNumber(item.latency_ms ?? item.latencyMs),
      };
    }),
    queues: (Array.isArray(input.queues)
      ? input.queues
      : Object.entries(asRecord(input.queues)).map(([queueKey, queue]) => ({
          ...asRecord(queue),
          id: queueKey,
          name: queueKey,
        }))
    ).map((entry) => {
      const item = asRecord(entry);
      return {
        id: asText(item.id ?? item.queue_key),
        name: asText(item.name ?? item.queue_key, "Fila"),
        pending: asNumber(item.pending),
        processing: asNumber(item.processing),
        failed: asNumber(item.failed),
        health: health(item.health ?? item.status),
      };
    }),
    traces: asList(input.traces).map((entry) => {
      const item = asRecord(entry);
      return {
        id: asText(item.id ?? item.trace_id),
        status: traceStatus(item.status ?? item.state),
        startedAt: asText(item.started_at ?? item.startedAt) || null,
        durationMs: asNullableNumber(item.duration_ms ?? item.durationMs),
        spans: asList(item.spans).map((span) => {
          const entry = asRecord(span);
          return {
            id: asText(entry.id ?? entry.span_id),
            name: asText(entry.name ?? entry.span_name, "Etapa"),
            componentId: asText(entry.component_id ?? entry.componentId) || null,
            status: traceStatus(entry.status ?? entry.state),
            durationMs: asNullableNumber(entry.duration_ms ?? entry.durationMs),
            occurredAt: asText(entry.occurred_at ?? entry.occurredAt) || null,
          };
        }),
      };
    }),
    errors: asList(input.errors).map((entry) => {
      const item = asRecord(entry);
      return {
        code: asText(item.code ?? item.reason_code, "TELEMETRY_ERROR"),
        componentId: asText(item.component_id ?? item.componentId) || null,
        occurredAt: asText(item.occurred_at ?? item.occurredAt) || null,
      };
    }),
  };
}

export function useEvaLiveMap(empresaId: string | null | undefined, enabled: boolean) {
  const queryClient = useQueryClient();
  const queryKey = useMemo(() => ["eva-live-map", empresaId] as const, [empresaId]);
  const query = useQuery({
    queryKey,
    enabled: Boolean(empresaId && enabled),
    staleTime: 8_000,
    retry: false,
    refetchInterval: enabled ? 20_000 : false,
    queryFn: async () => {
      const { data, error } = await evaRpc("eva_live_map_snapshot", { p_empresa_id: empresaId });
      if (error) throw new Error(error.message || "eva_live_map_snapshot_failed");
      return parseSnapshot(data);
    },
  });

  useEffect(() => {
    if (!empresaId || !enabled) return;
    // Realtime is an optimization only: the periodic RPC remains the source of
    // truth, and a missing publication never blocks this read-only surface.
    const channel = supabase
      .channel(`eva-live-map:${empresaId}`)
      .on(
        "postgres_changes",
        {
          event: "*",
          schema: "public",
          table: "eva_telemetry_events",
        },
        () => void queryClient.invalidateQueries({ queryKey }),
      )
      .subscribe();
    return () => void supabase.removeChannel(channel);
  }, [empresaId, enabled, queryClient, queryKey]);

  return { ...query, snapshot: query.data ?? EMPTY_SNAPSHOT };
}

export function useEvaLiveMapTrace(traceId: string | null) {
  return useQuery({
    queryKey: ["eva-live-map-trace", traceId],
    enabled: Boolean(traceId),
    staleTime: 8_000,
    retry: false,
    queryFn: async () => {
      const { data, error } = await evaRpc("eva_live_map_trace", { p_trace_id: traceId });
      if (error) throw new Error(error.message || "eva_live_map_trace_failed");
      const response = asRecord(data);
      const trace = asRecord(response.trace);
      return {
        id: asText(trace.id ?? trace.trace_id),
        status: traceStatus(trace.state ?? trace.status),
        startedAt: asText(trace.started_at ?? trace.startedAt) || null,
        durationMs: asNullableNumber(trace.duration_ms ?? trace.durationMs),
        spans: asList(response.spans).map((span) => {
          const entry = asRecord(span);
          return {
            id: asText(entry.id ?? entry.span_id),
            name: asText(entry.span_name ?? entry.name, "Etapa"),
            componentId: asText(entry.component_id ?? entry.componentId) || null,
            status: traceStatus(entry.state ?? entry.status),
            durationMs: asNullableNumber(entry.duration_ms ?? entry.durationMs),
            occurredAt: asText(entry.started_at ?? entry.occurred_at ?? entry.occurredAt) || null,
          };
        }),
      } satisfies EvaLiveMapTrace;
    },
  });
}
