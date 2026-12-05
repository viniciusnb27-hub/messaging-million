import { loadDispatchAuthorityRuntimeConfig } from "./dispatch-authority-config";

export type EvaWorkerLane =
  | "inbound"
  | "priority"
  | "ai"
  | "b2b"
  | "mei"
  | "followup"
  | "reconcile";

const QUEUE_BY_LANE: Record<EvaWorkerLane, string> = {
  inbound: "eva_inbound",
  priority: "eva_outbound_priority",
  ai: "eva_ai",
  b2b: "eva_outbound_b2b",
  mei: "eva_outbound_mei",
  followup: "eva_followup",
  reconcile: "eva_reconcile",
};

function required(name: string) {
  const value = process.env[name]?.trim();
  if (!value) throw new Error(`missing_env:${name}`);
  return value;
}

function positiveInt(name: string, fallback: number, max: number) {
  const parsed = Number(process.env[name] ?? fallback);
  if (!Number.isFinite(parsed) || parsed < 1) return fallback;
  return Math.min(max, Math.floor(parsed));
}

export function loadWorkerConfig() {
  const lane = required("EVA_QUEUE_LANE") as EvaWorkerLane;
  if (!(lane in QUEUE_BY_LANE)) throw new Error(`invalid_lane:${lane}`);

  return {
    lane,
    queueName: QUEUE_BY_LANE[lane],
    supabaseUrl: required("SUPABASE_URL"),
    serviceRoleKey: required("SUPABASE_SERVICE_ROLE_KEY"),
    outboundMessagesEnabled: process.env.OUTBOUND_MESSAGES_ENABLED === "true",
    dispatchAuthority: loadDispatchAuthorityRuntimeConfig(),
    pollIdleMs: positiveInt("EVA_QUEUE_POLL_IDLE_MS", 1_000, 60_000),
    pollIdleMaxMs: Math.max(
      positiveInt("EVA_QUEUE_POLL_IDLE_MS", 1_000, 60_000),
      positiveInt("EVA_QUEUE_POLL_IDLE_MAX_MS", 30_000, 300_000),
    ),
    maxReadCount: positiveInt("EVA_QUEUE_MAX_READ_COUNT", 5, 100),
    readBatchSize: positiveInt("EVA_QUEUE_READ_BATCH_SIZE", 25, 500),
    visibilityTimeoutSeconds: positiveInt("EVA_QUEUE_VT_SECONDS", 120, 3_600),
    concurrency: positiveInt("EVA_QUEUE_CONCURRENCY", 5, 100),
    releaseSha: process.env.EVA_RELEASE_SHA?.trim() || "unknown",
  };
}
