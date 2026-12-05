export const EVOLUTION_STAGES = ["LAB", "HML", "SHADOW", "CANARY", "PROMOTION"] as const;
export type EvolutionStage = (typeof EVOLUTION_STAGES)[number];
export type EvolutionStatus = "ACTIVE" | "PAUSED" | "ROLLED_BACK" | "PROMOTED";

export type ChangePassport = Readonly<{
  id: string;
  changeId: string;
  owner: string;
  purpose: string;
  risk: "LOW" | "MEDIUM" | "HIGH";
  createdAt: string;
  expiresAt: string;
  approvals: readonly string[];
  rollbackPlan: string;
  datasetIds: readonly string[];
}>;

export type EnvironmentLease = Readonly<{
  id: string;
  environment: Exclude<EvolutionStage, "PROMOTION">;
  createdAt: string;
  expiresAt: string;
  owner: string;
  status: "ACTIVE" | "EXPIRED" | "ORPHANED";
}>;

export type DatasetRecord = Readonly<{
  id: string;
  passportId: string;
  createdAt: string;
  expiresAt: string;
  status: "ACTIVE" | "EXPIRED" | "DESTROYED";
}>;

export type DestructionReceipt = Readonly<{
  receiptId: string;
  datasetId: string;
  passportId: string;
  destroyedAt: string;
  reason: "TTL_EXPIRED" | "ORPHAN_CLEANUP" | "ROLLBACK" | "MANUAL";
  proof: string;
}>;

export type EvolutionState = Readonly<{
  stage: EvolutionStage;
  status: EvolutionStatus;
  passport: ChangePassport;
  environment?: EnvironmentLease;
  datasets: readonly DatasetRecord[];
  history: readonly string[];
}>;

export type EvolutionEvent =
  | { type: "ADVANCE"; at: string; environment: EnvironmentLease }
  | { type: "PAUSE"; at: string; reason: string }
  | { type: "ROLLBACK"; at: string; reason: string }
  | { type: "PROMOTE"; at: string };

export function createSyntheticEvolutionRun(now = new Date().toISOString()): EvolutionState {
  const expiresAt = new Date(Date.parse(now) + 60 * 60 * 1000).toISOString();
  const passport: ChangePassport = {
    id: "CP-176",
    changeId: "eva-unified-all",
    owner: "Terra",
    purpose: "Human-testable governed Evolution Lab dry run",
    risk: "LOW",
    createdAt: now,
    expiresAt,
    approvals: ["human-test-gate"],
    rollbackPlan: "Discard synthetic run; no provider or production mutation",
    datasetIds: ["dataset:synthetic:cp-176"],
  };
  const initial = createEvolutionState(passport, [
    {
      id: "dataset:synthetic:cp-176",
      passportId: passport.id,
      createdAt: now,
      expiresAt,
      status: "ACTIVE",
    },
  ]);
  return transition(initial, {
    type: "ADVANCE",
    at: now,
    environment: {
      id: "env:synthetic:cp-176",
      environment: "HML",
      createdAt: now,
      expiresAt,
      owner: passport.owner,
      status: "ACTIVE",
    },
  });
}

const indexOf = (stage: EvolutionStage) => EVOLUTION_STAGES.indexOf(stage);

export function createEvolutionState(
  passport: ChangePassport,
  datasets: readonly DatasetRecord[] = [],
): EvolutionState {
  if (!passport.id || !passport.changeId || !passport.owner || !passport.rollbackPlan)
    throw new Error("INVALID_CHANGE_PASSPORT");
  if (Date.parse(passport.expiresAt) <= Date.parse(passport.createdAt))
    throw new Error("INVALID_PASSPORT_TTL");
  return { stage: "LAB", status: "ACTIVE", passport, datasets: [...datasets], history: ["LAB"] };
}

export function transition(state: EvolutionState, event: EvolutionEvent): EvolutionState {
  if (state.status === "PROMOTED" || state.status === "ROLLED_BACK")
    throw new Error("TERMINAL_EVOLUTION_STATE");
  if (event.type === "PAUSE")
    return { ...state, status: "PAUSED", history: [...state.history, `PAUSE:${event.reason}`] };
  if (event.type === "ROLLBACK")
    return {
      ...state,
      status: "ROLLED_BACK",
      history: [...state.history, `ROLLBACK:${event.reason}`],
    };
  if (state.status === "PAUSED") throw new Error("EVOLUTION_PAUSED");
  if (event.type === "PROMOTE") {
    if (state.stage !== "CANARY") throw new Error("PROMOTION_REQUIRES_CANARY");
    return {
      ...state,
      stage: "PROMOTION",
      status: "PROMOTED",
      history: [...state.history, "PROMOTION"],
    };
  }
  const expected = indexOf(state.stage) + 1;
  if (
    expected >= EVOLUTION_STAGES.length ||
    event.environment.environment !== EVOLUTION_STAGES[expected]
  )
    throw new Error("INVALID_STAGE_TRANSITION");
  if (Date.parse(event.environment.expiresAt) <= Date.parse(event.environment.createdAt))
    throw new Error("INVALID_ENVIRONMENT_TTL");
  return {
    ...state,
    stage: event.environment.environment,
    environment: event.environment,
    history: [...state.history, event.environment.environment],
  };
}

export function evaluateEnvironment(lease: EnvironmentLease, now: string): EnvironmentLease {
  if (lease.status !== "ACTIVE") return lease;
  const expired = Date.parse(now) >= Date.parse(lease.expiresAt);
  return expired ? { ...lease, status: "EXPIRED" } : lease;
}

export function markOrphan(
  lease: EnvironmentLease,
  now: string,
  ownerIds: readonly string[],
): EnvironmentLease {
  if (lease.status !== "ACTIVE") return lease;
  return !ownerIds.includes(lease.owner) || Date.parse(now) >= Date.parse(lease.expiresAt)
    ? { ...lease, status: "ORPHANED" }
    : lease;
}

export function destroyDataset(
  dataset: DatasetRecord,
  now: string,
  reason: DestructionReceipt["reason"],
): DestructionReceipt {
  if (dataset.status === "DESTROYED") throw new Error("DATASET_ALREADY_DESTROYED");
  if (reason === "TTL_EXPIRED" && Date.parse(now) < Date.parse(dataset.expiresAt))
    throw new Error("DATASET_TTL_NOT_EXPIRED");
  return {
    receiptId: `destruction:${dataset.id}:${now}`,
    datasetId: dataset.id,
    passportId: dataset.passportId,
    destroyedAt: now,
    reason,
    proof: `dataset=${dataset.id};destroyedAt=${now}`,
  };
}
