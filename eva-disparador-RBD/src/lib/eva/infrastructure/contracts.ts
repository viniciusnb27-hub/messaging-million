/**
 * Read-only, provider-neutral contracts for EVA infrastructure observation.
 * They intentionally contain neither connection details nor action commands.
 */
export const INFRA_EXTERNAL_EFFECTS = false as const;

export type InfraObservationState = "HEALTHY" | "DEGRADED" | "STALE" | "UNKNOWN" | "UNAVAILABLE";

export type InfraSeverity = "ATTENTION" | "WARNING" | "CRITICAL";
export type InfraNodeRole = "EVA" | "LLM" | "OTHER";
export type InfraResource = "CPU" | "RAM" | "STORAGE" | "NETWORK" | "GPU" | "OTHER";
export type InfraCapacityState =
  | "NO_ACTION"
  | "WATCH"
  | "PLAN_UPGRADE"
  | "UPGRADE_RECOMMENDED"
  | "INSUFFICIENT_DATA";

export type InfraMetricPoint = { ts: string; value: number | null };

export type InfraRawServerObservation = {
  serverId: string;
  displayName: string;
  role: InfraNodeRole;
  observedAt: string | null;
  reachable: boolean | null;
  cpuUtilizationPct: number | null;
  cores: number | null;
  load1: number | null;
  load5: number | null;
  load15: number | null;
  memoryTotalBytes: number | null;
  memoryUsedBytes: number | null;
  memoryAvailableBytes: number | null;
  swapTotalBytes: number | null;
  swapUsedBytes: number | null;
  storageTotalBytes: number | null;
  storageUsedBytes: number | null;
  storageAvailableBytes: number | null;
  networkRxBytesPerSecond: number | null;
  networkTxBytesPerSecond: number | null;
  networkRxBytesToday: number | null;
  networkTxBytesToday: number | null;
  networkRxBytesMonth: number | null;
  networkTxBytesMonth: number | null;
  networkErrorRate: number | null;
  networkDroppedRate: number | null;
  uptimeSeconds: number | null;
};

export type InfraServerSummary = Omit<InfraRawServerObservation, "observedAt" | "reachable"> & {
  observedAt: string | null;
  freshnessSeconds: number | null;
  state: InfraObservationState;
  online: boolean | null;
  memoryUtilizationPct: number | null;
  swapUtilizationPct: number | null;
  storageUtilizationPct: number | null;
  rxMbps: number | null;
  txMbps: number | null;
  externalEffects: false;
};

export type InfraAlert = {
  id: string;
  serverId: string;
  metricKey: string;
  severity: InfraSeverity;
  state: "ACTIVE";
  reasonCode: InfraReasonCode;
  currentValue: number | null;
  thresholdValue: number | null;
  windowSeconds: number | null;
  message: string;
};

export type InfraCapacityRecommendation = {
  serverId: string;
  resource: InfraResource;
  state: InfraCapacityState;
  confidence: number | null;
  reasonCodes: InfraReasonCode[];
  evidenceWindow: string;
  projectedThresholdAt: string | null;
  humanSummary: string;
};

export type InfraReasonCode =
  | "CPU_SUSTAINED_HIGH"
  | "CPU_SPIKE_TRANSIENT"
  | "LOAD_SUSTAINED_HIGH"
  | "MEMORY_PRESSURE_HIGH"
  | "SWAP_PRESSURE_HIGH"
  | "STORAGE_USAGE_HIGH"
  | "STORAGE_THRESHOLD_PROJECTED"
  | "NETWORK_ERRORS_HIGH"
  | "NETWORK_DROPS_HIGH"
  | "SERVER_UNREACHABLE"
  | "TELEMETRY_STALE"
  | "INSUFFICIENT_HISTORY";
