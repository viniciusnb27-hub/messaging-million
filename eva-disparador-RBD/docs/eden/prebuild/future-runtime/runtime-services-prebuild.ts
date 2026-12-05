// PREBUILD ONLY — pure runtime logic candidates. No external effects.
import type {
  EvaPolicyDecision,
  EvaPolicyTier,
  EvaCapacityState,
  EvaCustomerLifecycleState,
} from "./contracts";
import { EVA_POLICY_PRECEDENCE } from "./contracts";

const tierRank = new Map<EvaPolicyTier, number>(
  EVA_POLICY_PRECEDENCE.map((tier, index) => [tier, index]),
);

export function arbitratePolicies(decisions: EvaPolicyDecision[]): EvaPolicyDecision | null {
  if (decisions.length === 0) return null;
  return [...decisions].sort(
    (a, b) => (tierRank.get(a.tier) ?? 999) - (tierRank.get(b.tier) ?? 999),
  )[0];
}

export interface DeterministicLeadScoreInput {
  fit: number;
  intent: number;
  engagement: number;
  timing: number;
  value: number;
}

export function calculateLeadScore(input: DeterministicLeadScoreInput): number {
  const values = [input.fit, input.intent, input.engagement, input.timing, input.value];
  if (values.some((v) => !Number.isFinite(v) || v < 0 || v > 20))
    throw new Error("INVALID_SCORE_COMPONENT");
  return values.reduce((sum, value) => sum + value, 0);
}

const lifecycleTransitions: Record<
  EvaCustomerLifecycleState,
  readonly EvaCustomerLifecycleState[]
> = {
  WON: ["PAYMENT_CONFIRMED", "CANCEL_REQUESTED"],
  PAYMENT_CONFIRMED: ["REGISTRATION_PENDING", "REGISTERED", "CANCEL_REQUESTED"],
  REGISTRATION_PENDING: ["REGISTERED", "CANCEL_REQUESTED"],
  REGISTERED: ["ACTIVATION_PENDING", "ACTIVE", "CANCEL_REQUESTED"],
  ACTIVATION_PENDING: ["ACTIVE", "CANCEL_REQUESTED"],
  ACTIVE: ["LOW_USAGE", "AT_RISK", "CANCEL_REQUESTED"],
  LOW_USAGE: ["ACTIVE", "AT_RISK", "CANCEL_REQUESTED"],
  AT_RISK: ["ACTIVE", "CANCEL_REQUESTED"],
  CANCEL_REQUESTED: ["CANCELLED", "ACTIVE"],
  CANCELLED: ["WINBACK_ELIGIBLE"],
  WINBACK_ELIGIBLE: ["WON"],
};

export function assertLifecycleTransition(
  from: EvaCustomerLifecycleState,
  to: EvaCustomerLifecycleState,
): void {
  if (!lifecycleTransitions[from].includes(to))
    throw new Error(`INVALID_LIFECYCLE_TRANSITION:${from}->${to}`);
}

export interface EvaCapacitySignals {
  providerHealthy: boolean;
  humanQueueRatio: number;
  handoffSlaBreachRatio: number;
  dataQualityGap: boolean;
}

export function computeCapacityState(signals: EvaCapacitySignals): EvaCapacityState {
  if (signals.dataQualityGap) return "STOP_RECOMMENDED";
  if (
    !signals.providerHealthy ||
    signals.humanQueueRatio >= 1.5 ||
    signals.handoffSlaBreachRatio >= 0.5
  )
    return "STOP_REQUIRED";
  if (signals.humanQueueRatio >= 1.0 || signals.handoffSlaBreachRatio >= 0.25) return "THROTTLE";
  if (signals.humanQueueRatio >= 0.75 || signals.handoffSlaBreachRatio >= 0.1) return "WARNING";
  return "NORMAL";
}

export interface CircuitBudget {
  maxHops: number;
  maxAgentRetries: number;
  maxToolRetries: number;
  deadlineMs: number;
}

export function assertCircuitBudget(
  input: { hops: number; agentRetries: number; toolRetries: number; elapsedMs: number },
  budget: CircuitBudget,
): void {
  if (input.hops > budget.maxHops) throw new Error("CIRCUIT_MAX_HOPS");
  if (input.agentRetries > budget.maxAgentRetries) throw new Error("CIRCUIT_AGENT_RETRIES");
  if (input.toolRetries > budget.maxToolRetries) throw new Error("CIRCUIT_TOOL_RETRIES");
  if (input.elapsedMs > budget.deadlineMs) throw new Error("CIRCUIT_DEADLINE");
}
