// Yatta Aquecimento via AUTOMIND (maturador externo do Raul).
//
// The owner enrolls a pool chip in Automind ("Aquecer com Automind"), Automind
// keeps it talking for N days (default 7), then Eva takes it out and the chip
// pipeline moves it to the sales rotation. This file holds the rules and the
// two-phase flow (begin in the database -> Automind call -> finish in the
// database) with every dependency injected, so the Edge Functions and the unit
// tests share it and the tests never reach the network.
//
// Gates: nothing reaches Automind unless AUTOMIND_WARMUP_ENABLED=true and the
// company is the fixed tenant AUTOMIND_WARMUP_EMPRESA_ID. Enrolling a chip bought
// through Salvy also needs the owner's chip budget switched on (kill switch, checked
// by the database); an own chip is governed by the flag alone.
// A timeout or an ambiguous answer finishes as `unknown` and is never retried
// by Eva: only the owner resolves it after checking with Automind.
import { RaulMaturadorError } from "./raulMaturador.ts";

export const AUTOMIND_DEFAULT_REQUIRED_DAYS = 7;
export const AUTOMIND_READY_SCORE = 70;

export type AutomindStatus =
  | "none"
  | "enrolling"
  | "enrolled"
  | "removing"
  | "removed"
  | "error"
  | "unknown";
export type AutomindTrigger = "manual" | "kill_switch" | "retired" | "ready" | "dispatch";

export type AutomindEnv = {
  AUTOMIND_WARMUP_ENABLED?: string;
  AUTOMIND_WARMUP_EMPRESA_ID?: string;
  /** Ciclo automático (sai ao disparar, volta ocioso). Também exige a flag eva.aquecimento_ciclo. */
  AUTOMIND_WARMUP_CYCLE_ENABLED?: string;
  AUTOMIND_WARMUP_IDLE_HOURS?: string;
};

export type AutomindGate =
  | { enabled: true; code: null }
  | { enabled: false; code: "automind_warmup_disabled" | "automind_tenant_not_allowed" };

/** Both the flag and the fixed tenant must match; anything else is closed. */
export function automindWarmupGate(env: AutomindEnv, empresaId: string | null): AutomindGate {
  if ((env.AUTOMIND_WARMUP_ENABLED ?? "").trim().toLowerCase() !== "true") {
    return { enabled: false, code: "automind_warmup_disabled" };
  }
  const tenant = (env.AUTOMIND_WARMUP_EMPRESA_ID ?? "").trim().toLowerCase();
  if (!tenant || !empresaId || tenant !== empresaId.trim().toLowerCase()) {
    return { enabled: false, code: "automind_tenant_not_allowed" };
  }
  return { enabled: true, code: null };
}

export type AutomindFailure = { outcome: "error" | "unknown"; code: string };

/**
 * A refusal Automind (or the configuration) gave for sure is `error`: nothing
 * happened outside. A timeout, a 5xx or a broken transport may or may not have
 * enrolled the chip: `unknown`, never retried automatically.
 */
export function classifyAutomindFailure(error: unknown): AutomindFailure {
  if (error instanceof RaulMaturadorError) {
    const definite = ["configuration", "validation", "authentication", "rate_limit", "rejected"];
    return {
      outcome: definite.includes(error.category) ? "error" : "unknown",
      code: error.code,
    };
  }
  return { outcome: "unknown", code: "automind_unexpected_failure" };
}

export type AutomindReadinessInput = {
  daysInWarmup: number;
  requiredDays: number;
  connected: boolean;
  healthScore: number;
  failureStreak: number;
  released: boolean;
};

export type AutomindReadiness = { score: number; ready: boolean; reasons: string[] };

/** Mirrors private.eva_automind_state so the dashboard can explain the number. */
export function automindReadiness(input: AutomindReadinessInput): AutomindReadiness {
  const required = Math.max(1, Math.floor(input.requiredDays || AUTOMIND_DEFAULT_REQUIRED_DAYS));
  const days = Math.max(
    0,
    Math.floor(Number.isFinite(input.daysInWarmup) ? input.daysInWarmup : 0),
  );
  const health = Math.max(
    0,
    Math.min(1, Number.isFinite(input.healthScore) ? input.healthScore : 1),
  );
  const streak = Math.max(0, input.failureStreak || 0);
  let score =
    60 * Math.min(1, days / required) + 25 * health + (input.connected ? 15 : 0) - 10 * streak;
  if (!input.connected) score = Math.min(score, 40);
  score = Math.round(Math.max(0, Math.min(100, score)));
  const reasons: string[] = [];
  if (days < required) reasons.push(`faltam ${required - days} dia(s) no Automind`);
  if (!input.connected) reasons.push("desconectado na UAZAPI");
  if (streak > 0) reasons.push("falhas seguidas no provedor");
  return { score, ready: input.released || days >= required, reasons };
}

// ---------------------------------------------------------------------------
// Two-phase flow

type RpcResult = { data: unknown; error: { code?: string; message?: string } | null };
export type RpcClient = {
  rpc: (fn: string, args: Record<string, unknown>) => PromiseLike<RpcResult>;
};

type ProvisionFn = (
  input: { provider: string; instanceName: string; token: string },
  options?: { timeoutMs?: number },
) => Promise<unknown>;
type RemoveFn = (
  input: { provider: string; instanceName: string },
  options?: { timeoutMs?: number },
) => Promise<unknown>;

export type AutomindDeps = {
  /** Service-role client: finishes attempts, automatic removals, pipeline. */
  service: RpcClient;
  /** Reads the chip's own UAZAPI instance token on the server. Never logged. */
  loadInstanceToken: (deviceId: string) => Promise<string>;
  provision: ProvisionFn;
  remove: RemoveFn;
  newAttemptKey?: () => string;
  timeoutMs?: number;
};

export class AutomindOperationError extends Error {
  constructor(
    public readonly status: number,
    public readonly code: string,
    message: string,
  ) {
    super(message);
    this.name = "AutomindOperationError";
  }
}

export type AutomindResult = {
  operation: "enroll" | "remove";
  deviceId: string;
  /** true only when Automind was actually called in this request. */
  called: boolean;
  status: AutomindStatus;
  code: string | null;
  externalEffects: boolean | "unknown";
};

type BeginReceipt = {
  allowed?: boolean;
  attemptKey?: string;
  instanceName?: string;
  runtimeProvider?: string;
  status?: AutomindStatus;
};

function beginFailure(code: string, error: { code?: string }): AutomindOperationError {
  if (error.code === "42501")
    return new AutomindOperationError(403, `${code}_forbidden`, "Só o dono (C-Level ativo).");
  if (error.code === "23514" || error.code === "22023")
    return new AutomindOperationError(409, code, "O chip não pode mudar de estado agora.");
  return new AutomindOperationError(503, code, "Aquecimento indisponível.");
}

async function finish(
  deps: AutomindDeps,
  deviceId: string,
  attemptKey: string,
  outcome: "enrolled" | "removed" | "error" | "unknown",
  code: string | null,
) {
  const { error } = await deps.service.rpc("eva_automind_finish", {
    p_device_id: deviceId,
    p_attempt_key: attemptKey,
    p_outcome: outcome,
    p_error_code: code,
  });
  if (error) {
    throw new AutomindOperationError(
      503,
      "automind_audit_unavailable",
      "O resultado do Automind não pôde ser registrado; confira antes de tentar de novo.",
    );
  }
}

/** Owner action "Aquecer com Automind". `owner` is the caller's user client. */
export async function enrollInAutomind(
  deps: AutomindDeps,
  owner: RpcClient,
  input: { empresaId: string; deviceId: string },
): Promise<AutomindResult> {
  return enrollWith(deps, owner, "eva_automind_enroll_begin", input, {});
}

/** Ciclo: volta ao Automind um chip ocioso (service role, flag eva.aquecimento_ciclo no banco). */
export async function cycleEnrollInAutomind(
  deps: AutomindDeps,
  input: { empresaId: string; deviceId: string },
  idleHours: number,
): Promise<AutomindResult> {
  return enrollWith(deps, deps.service, "eva_automind_cycle_enroll_begin", input, {
    p_idle_hours: idleHours,
  });
}

async function enrollWith(
  deps: AutomindDeps,
  caller: RpcClient,
  beginRpc: string,
  input: { empresaId: string; deviceId: string },
  extra: Record<string, unknown>,
): Promise<AutomindResult> {
  const attemptKey = (deps.newAttemptKey ?? (() => crypto.randomUUID()))();
  const { data, error } = await caller.rpc(beginRpc, {
    p_empresa_id: input.empresaId,
    p_device_id: input.deviceId,
    p_attempt_key: attemptKey,
    ...extra,
  });
  if (error) throw beginFailure("automind_enroll_refused", error);
  const begin = (data ?? {}) as BeginReceipt;
  const base = { operation: "enroll" as const, deviceId: input.deviceId };
  if (begin.allowed !== true || begin.attemptKey !== attemptKey) {
    // Already enrolled, in flight or unknown: idempotent, Automind is not called.
    return {
      ...base,
      called: false,
      status: begin.status ?? "unknown",
      code: null,
      externalEffects: false,
    };
  }

  let token: string;
  try {
    token = (await deps.loadInstanceToken(input.deviceId)).trim();
    if (!token) throw new Error("empty");
  } catch {
    await finish(deps, input.deviceId, attemptKey, "error", "automind_token_missing");
    return {
      ...base,
      called: false,
      status: "error",
      code: "automind_token_missing",
      externalEffects: false,
    };
  }

  try {
    await deps.provision(
      {
        provider: begin.runtimeProvider ?? "uazapi",
        instanceName: begin.instanceName ?? "",
        token,
      },
      { timeoutMs: deps.timeoutMs },
    );
  } catch (failure) {
    const { outcome, code } = classifyAutomindFailure(failure);
    await finish(deps, input.deviceId, attemptKey, outcome, code);
    return {
      ...base,
      called: true,
      status: outcome,
      code,
      externalEffects: outcome === "unknown" ? "unknown" : false,
    };
  }
  await finish(deps, input.deviceId, attemptKey, "enrolled", null);
  return { ...base, called: true, status: "enrolled", code: null, externalEffects: true };
}

/**
 * "Tirar do aquecimento". `caller` is the owner's user client for a manual
 * removal, or the service client for kill_switch / retired / ready.
 */
export async function removeFromAutomind(
  deps: AutomindDeps,
  caller: RpcClient,
  input: { empresaId: string; deviceId: string; trigger: AutomindTrigger },
): Promise<AutomindResult> {
  const attemptKey = (deps.newAttemptKey ?? (() => crypto.randomUUID()))();
  const { data, error } = await caller.rpc("eva_automind_remove_begin", {
    p_empresa_id: input.empresaId,
    p_device_id: input.deviceId,
    p_attempt_key: attemptKey,
    p_trigger: input.trigger,
  });
  if (error) throw beginFailure("automind_remove_refused", error);
  const begin = (data ?? {}) as BeginReceipt;
  const base = { operation: "remove" as const, deviceId: input.deviceId };
  if (begin.allowed !== true || begin.attemptKey !== attemptKey) {
    return {
      ...base,
      called: false,
      status: begin.status ?? "unknown",
      code: null,
      externalEffects: false,
    };
  }
  try {
    await deps.remove(
      { provider: begin.runtimeProvider ?? "uazapi", instanceName: begin.instanceName ?? "" },
      { timeoutMs: deps.timeoutMs },
    );
  } catch (failure) {
    const { outcome, code } = classifyAutomindFailure(failure);
    await finish(deps, input.deviceId, attemptKey, outcome, code);
    return {
      ...base,
      called: true,
      status: outcome,
      code,
      externalEffects: outcome === "unknown" ? "unknown" : false,
    };
  }
  await finish(deps, input.deviceId, attemptKey, "removed", null);
  return { ...base, called: true, status: "removed", code: null, externalEffects: true };
}

export type AutomindDeviceState = {
  status: AutomindStatus;
  lastOperation?: "enroll" | "remove" | null;
  ready: boolean;
  stale?: boolean;
  daysInWarmup: number;
  requiredDays: number;
  empresaId?: string | null;
  warmingRunId?: string | null;
};

export async function readAutomindState(
  deps: AutomindDeps,
  deviceId: string,
): Promise<AutomindDeviceState> {
  const { data, error } = await deps.service.rpc("eva_automind_device_state", {
    p_device_id: deviceId,
  });
  if (error || !data)
    throw new AutomindOperationError(
      503,
      "automind_state_unavailable",
      "Aquecimento indisponível.",
    );
  return data as AutomindDeviceState;
}

export type SweepItem = { empresaId: string; deviceId: string; trigger: AutomindTrigger };
export type SweepResult = {
  checked: number;
  results: Array<{
    deviceId: string;
    trigger: AutomindTrigger;
    outcome: string;
    code?: string | null;
    runAssigned?: boolean;
  }>;
};

/**
 * Scheduler: take out of Automind every confirmed chip whose budget was
 * switched off, that left the pool, or that finished its days; a finished
 * chip of the chip pipeline then moves to the sales rotation.
 */
export async function sweepAutomind(
  deps: AutomindDeps,
  env: AutomindEnv,
  limit = 20,
): Promise<SweepResult> {
  if ((env.AUTOMIND_WARMUP_ENABLED ?? "").trim().toLowerCase() !== "true") {
    throw new AutomindOperationError(423, "automind_warmup_disabled", "Automind desligado.");
  }
  const { data, error } = await deps.service.rpc("eva_automind_due_removals", { p_limit: limit });
  if (error)
    throw new AutomindOperationError(
      503,
      "automind_sweep_unavailable",
      "Aquecimento indisponível.",
    );
  const items = (Array.isArray(data) ? data : []) as SweepItem[];
  const results: SweepResult["results"] = [];
  for (const item of items) {
    if (!automindWarmupGate(env, item.empresaId).enabled) {
      results.push({
        deviceId: item.deviceId,
        trigger: item.trigger,
        outcome: "tenant_not_allowed",
      });
      continue;
    }
    try {
      const removal = await removeFromAutomind(deps, deps.service, item);
      let runAssigned = false;
      if (item.trigger === "ready" && removal.status === "removed") {
        runAssigned = await assignWarmingRun(deps, item.deviceId);
      }
      results.push({
        deviceId: item.deviceId,
        trigger: item.trigger,
        outcome: removal.status,
        code: removal.code,
        runAssigned,
      });
    } catch (failure) {
      results.push({
        deviceId: item.deviceId,
        trigger: item.trigger,
        outcome: "failed",
        code: failure instanceof AutomindOperationError ? failure.code : "automind_sweep_failed",
      });
    }
  }
  return { checked: items.length, results };
}

/** True while Automind may still be talking on the chip. */
export function stillInAutomind(state: Pick<AutomindDeviceState, "status" | "lastOperation">) {
  return (
    ["enrolling", "enrolled", "removing", "unknown"].includes(state.status) ||
    (state.status === "error" && state.lastOperation === "remove")
  );
}

export type WarmingDecision =
  | { kind: "enroll" }
  | { kind: "wait"; waitingFor: string }
  | { kind: "remove_then_assign" }
  | { kind: "assign" };

/**
 * Chip pipeline, step `warming` (= in Automind). Mirrors the database checks
 * of eva_chip_pipeline_assign_after_warmup so the owner gets a clear "waiting".
 */
export function warmingDecision(state: AutomindDeviceState, gateOpen: boolean): WarmingDecision {
  if (state.stale || state.status === "unknown")
    return { kind: "wait", waitingFor: "automind_unknown" };
  if (state.status === "enrolling" || state.status === "removing")
    return { kind: "wait", waitingFor: "automind_in_flight" };
  if (state.status === "error" && state.lastOperation === "remove")
    return { kind: "wait", waitingFor: "automind_error" };
  if (!state.ready) {
    if (state.status === "none")
      return gateOpen ? { kind: "enroll" } : { kind: "wait", waitingFor: "automind_disabled" };
    if (state.status === "error") return { kind: "wait", waitingFor: "automind_error" };
    if (state.status === "removed") return { kind: "wait", waitingFor: "automind_removed_early" };
    return { kind: "wait", waitingFor: "automind_days" };
  }
  if (state.status === "enrolled")
    return gateOpen
      ? { kind: "remove_then_assign" }
      : { kind: "wait", waitingFor: "automind_disabled" };
  return { kind: "assign" };
}

/** Moves the chip pipeline run warming this chip to `assigned`, if any. */
export async function assignWarmingRun(deps: AutomindDeps, deviceId: string): Promise<boolean> {
  const state = await readAutomindState(deps, deviceId);
  if (!state.warmingRunId) return false;
  const { error } = await deps.service.rpc("eva_chip_pipeline_assign_after_warmup", {
    p_run_id: state.warmingRunId,
  });
  return !error;
}

// ---------------------------------------------------------------------------
// Ciclo automático: o chip sai do Automind quando entra em disparo e volta depois de
// AUTOMIND_WARMUP_IDLE_HOURS sem envio. O banco escolhe (eva_automind_cycle_plan, flags
// eva.aquecimento_ciclo e eva.aquecimento_observado); aqui só se executa.

export function automindCycleConfig(env: AutomindEnv): { enabled: boolean; idleHours: number } {
  const enabled =
    (env.AUTOMIND_WARMUP_ENABLED ?? "").trim().toLowerCase() === "true" &&
    (env.AUTOMIND_WARMUP_CYCLE_ENABLED ?? "").trim().toLowerCase() === "true";
  const parsed = Number.parseInt(env.AUTOMIND_WARMUP_IDLE_HOURS ?? "", 10);
  const idleHours = Number.isFinite(parsed) ? Math.max(1, Math.min(168, parsed)) : 6;
  return { enabled, idleHours };
}

export type CycleResult = {
  enabled: boolean;
  results: Array<{
    deviceId: string;
    operation: "remove" | "enroll";
    outcome: string;
    code?: string | null;
  }>;
};

export async function cycleAutomind(
  deps: AutomindDeps,
  env: AutomindEnv,
  limit = 20,
): Promise<CycleResult> {
  const config = automindCycleConfig(env);
  if (!config.enabled) return { enabled: false, results: [] };
  const { data, error } = await deps.service.rpc("eva_automind_cycle_plan", {
    p_idle_hours: config.idleHours,
    p_limit: limit,
  });
  if (error)
    throw new AutomindOperationError(
      503,
      "automind_cycle_unavailable",
      "Aquecimento indisponível.",
    );
  const plan = (data ?? {}) as {
    remove?: Array<{ empresaId: string; deviceId: string }>;
    enroll?: Array<{ empresaId: string; deviceId: string }>;
  };
  const results: CycleResult["results"] = [];
  const run = async (
    item: { empresaId: string; deviceId: string },
    operation: "remove" | "enroll",
  ) => {
    if (!automindWarmupGate(env, item.empresaId).enabled) {
      results.push({ deviceId: item.deviceId, operation, outcome: "tenant_not_allowed" });
      return;
    }
    try {
      const result =
        operation === "remove"
          ? await removeFromAutomind(deps, deps.service, { ...item, trigger: "dispatch" })
          : await cycleEnrollInAutomind(deps, item, config.idleHours);
      results.push({
        deviceId: item.deviceId,
        operation,
        outcome: result.status,
        code: result.code,
      });
    } catch (failure) {
      results.push({
        deviceId: item.deviceId,
        operation,
        outcome: "failed",
        code: failure instanceof AutomindOperationError ? failure.code : "automind_cycle_failed",
      });
    }
  };
  for (const item of plan.remove ?? []) await run(item, "remove");
  for (const item of plan.enroll ?? []) await run(item, "enroll");
  return { enabled: true, results };
}
