import {
  INFRA_EXTERNAL_EFFECTS,
  type InfraRawServerObservation,
  type InfraServerSummary,
} from "./contracts";

export const DEFAULT_INFRA_FRESHNESS_SECONDS = 60;

function percent(part: number | null, total: number | null): number | null {
  if (part == null || total == null || total <= 0) return null;
  return Math.max(0, Math.min(100, (part / total) * 100));
}

function megabitsPerSecond(bytesPerSecond: number | null): number | null {
  return bytesPerSecond == null ? null : (bytesPerSecond * 8) / 1_000_000;
}

export function normalizeInfraServerObservation(
  observation: InfraRawServerObservation,
  nowMs = Date.now(),
  staleAfterSeconds = DEFAULT_INFRA_FRESHNESS_SECONDS,
): InfraServerSummary {
  const observedMs = observation.observedAt
    ? new Date(observation.observedAt).getTime()
    : Number.NaN;
  const freshnessSeconds = Number.isFinite(observedMs)
    ? Math.max(0, (nowMs - observedMs) / 1_000)
    : null;
  const state =
    observation.reachable === false
      ? "UNAVAILABLE"
      : observation.reachable == null || freshnessSeconds == null
        ? "UNKNOWN"
        : freshnessSeconds > staleAfterSeconds
          ? "STALE"
          : "HEALTHY";

  return {
    ...observation,
    online: observation.reachable,
    freshnessSeconds,
    state,
    memoryUtilizationPct: percent(observation.memoryUsedBytes, observation.memoryTotalBytes),
    swapUtilizationPct: percent(observation.swapUsedBytes, observation.swapTotalBytes),
    storageUtilizationPct: percent(observation.storageUsedBytes, observation.storageTotalBytes),
    rxMbps: megabitsPerSecond(observation.networkRxBytesPerSecond),
    txMbps: megabitsPerSecond(observation.networkTxBytesPerSecond),
    externalEffects: INFRA_EXTERNAL_EFFECTS,
  };
}
