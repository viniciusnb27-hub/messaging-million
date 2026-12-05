import { PROCESS_CONTRACTS, type ProcessId } from "./contracts";

export type ProcessState = string;

export type TransitionContext = {
  approved?: boolean;
  paid?: boolean;
};

export type ProcessInstance = {
  processId: ProcessId;
  state: ProcessState;
};

export type TransitionDecision =
  | { allowed: true; process: ProcessInstance }
  | { allowed: false; reason: TransitionRejection };

export type TransitionRejection =
  | "unknown_process"
  | "unknown_state"
  | "non_sequential_transition"
  | "approval_required"
  | "payment_required"
  | "closed_process_is_immutable";

function isClosed(state: ProcessState): boolean {
  return state === "closed";
}

/**
 * Applies one transition from the process contract, without persistence or
 * external effects. The returned instance is always a new value.
 */
export function transitionProcess(
  instance: ProcessInstance,
  nextState: ProcessState,
  context: TransitionContext = {},
): TransitionDecision {
  const contract = PROCESS_CONTRACTS[instance.processId];
  if (!contract) return { allowed: false, reason: "unknown_process" };
  if (
    !contract.states.includes(instance.state as never) ||
    !contract.states.includes(nextState as never)
  ) {
    return { allowed: false, reason: "unknown_state" };
  }
  if (isClosed(instance.state)) {
    return { allowed: false, reason: "closed_process_is_immutable" };
  }

  const transition = contract.transitions.find(
    ([from, to]) => from === instance.state && to === nextState,
  );
  if (!transition) return { allowed: false, reason: "non_sequential_transition" };

  if (nextState === "payment" && context.approved !== true) {
    return { allowed: false, reason: "approval_required" };
  }
  if (nextState === "reconciliation" && context.paid !== true) {
    return { allowed: false, reason: "payment_required" };
  }

  return { allowed: true, process: { ...instance, state: nextState } };
}

export function transition(
  processId: ProcessId,
  currentState: ProcessState,
  nextState: ProcessState,
  context?: TransitionContext,
): TransitionDecision {
  return transitionProcess({ processId, state: currentState }, nextState, context);
}
