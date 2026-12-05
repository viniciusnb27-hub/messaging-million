import type { InfraMetricPoint, InfraObservationState, InfraServerSummary } from "./contracts";
import { normalizeInfraServerObservation } from "./normalization";

/** Read-only boundary for a future private collector. Implementations must not mutate hosts. */
export type InfraObservationAdapter = {
  readonly id: string;
  readonly role: "EVA" | "LLM" | "OTHER";
  observe(): Promise<Awaited<ReturnType<typeof normalizeInfraServerObservation>> | null>;
};

export type InfraLinkState = "HEALTHY" | "DEGRADED" | "UNKNOWN" | "UNAVAILABLE";
export type InfraLinkSnapshot = {
  source: "LOCAL_DEMO" | "PRIVATE_READ_ONLY";
  state: InfraLinkState;
  observedAt: string | null;
  latencyMs: number | null;
  externalEffects: false;
  reason: "NOT_PROBED" | "PROBE_OK" | "PROBE_FAILED" | "TELEMETRY_STALE";
};

export type InfraControlSnapshot = {
  generatedAt: string;
  source: "LOCAL_DEMO" | "PRIVATE_READ_ONLY";
  nodes: readonly InfraServerSummary[];
  history: Readonly<Record<string, readonly InfraMetricPoint[]>>;
  evaToLlm: InfraLinkSnapshot;
  externalEffects: false;
};

/** Builds a deterministic snapshot from supplied observations; no network calls occur here. */
export function buildInfraControlSnapshot(input: {
  observations: readonly Parameters<typeof normalizeInfraServerObservation>[0][];
  nowMs?: number;
  source?: InfraControlSnapshot["source"];
  history?: Readonly<Record<string, readonly InfraMetricPoint[]>>;
  evaToLlm?: Partial<InfraLinkSnapshot>;
}): InfraControlSnapshot {
  const nowMs = input.nowMs ?? Date.now();
  const nodes = input.observations.map((item) => normalizeInfraServerObservation(item, nowMs));
  const link: InfraLinkSnapshot = {
    source: input.source ?? "LOCAL_DEMO",
    state: "UNKNOWN",
    observedAt: null,
    latencyMs: null,
    externalEffects: false,
    reason: "NOT_PROBED",
    ...input.evaToLlm,
  };
  return {
    generatedAt: new Date(nowMs).toISOString(),
    source: input.source ?? "LOCAL_DEMO",
    nodes,
    history: input.history ?? {},
    evaToLlm: link,
    externalEffects: false,
  };
}

export function worstInfraState(states: readonly InfraObservationState[]): InfraObservationState {
  const order: InfraObservationState[] = ["UNAVAILABLE", "STALE", "DEGRADED", "UNKNOWN", "HEALTHY"];
  return states.reduce(
    (worst, state) => (order.indexOf(state) < order.indexOf(worst) ? state : worst),
    "HEALTHY",
  );
}
