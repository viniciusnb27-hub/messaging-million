import type {
  WorkflowActionDefinition,
  WorkflowDefinition,
  WorkflowRequirement,
  WorkflowTransitionDefinition,
} from "./types.js";

export interface WorkflowInstanceSnapshot {
  workflowCode: string;
  workflowVersion: number;
  state: string;
  entityId: string;
  data: Record<string, unknown>;
}

export interface PlannedWorkflowTransition {
  transition: WorkflowTransitionDefinition;
  previousState: string;
  nextState: string;
  actions: WorkflowActionDefinition[];
  requirementResults: Array<{ code: string; passed: boolean; message: string }>;
}

function readPath(data: Record<string, unknown>, path: string): unknown {
  return path.split(".").reduce<unknown>((current, key) => {
    if (current && typeof current === "object" && key in current) {
      return (current as Record<string, unknown>)[key];
    }
    return undefined;
  }, data);
}

function requirementPasses(
  requirement: WorkflowRequirement,
  data: Record<string, unknown>,
): boolean {
  const actual = readPath(data, requirement.fieldPath);
  switch (requirement.operator) {
    case "EXISTS":
      return actual !== undefined && actual !== null && actual !== "";
    case "EQUALS":
      return actual === requirement.expected;
    case "NOT_EQUALS":
      return actual !== requirement.expected;
    case "IN":
      return Array.isArray(requirement.expected) && requirement.expected.includes(actual);
    case "GREATER_THAN":
      return (
        typeof actual === "number" &&
        typeof requirement.expected === "number" &&
        actual > requirement.expected
      );
    case "LESS_THAN":
      return (
        typeof actual === "number" &&
        typeof requirement.expected === "number" &&
        actual < requirement.expected
      );
  }
}

export function planWorkflowTransition(input: {
  definition: WorkflowDefinition;
  instance: WorkflowInstanceSnapshot;
  transitionCode: string;
  actorRoles: readonly string[];
  eventData?: Record<string, unknown>;
}): PlannedWorkflowTransition {
  if (
    input.instance.workflowCode !== input.definition.code ||
    input.instance.workflowVersion !== input.definition.version
  ) {
    throw new Error("Workflow instance and definition do not match.");
  }
  const transition = input.definition.transitions.find(
    (item) => item.code === input.transitionCode,
  );
  if (!transition) throw new Error(`Workflow transition not found: ${input.transitionCode}.`);
  if (transition.fromState !== input.instance.state) {
    throw new Error(`Transition ${transition.code} cannot start from ${input.instance.state}.`);
  }
  if (
    transition.allowedRoles.length > 0 &&
    !transition.allowedRoles.some((role) => input.actorRoles.includes(role))
  ) {
    throw new Error(`Actor cannot execute transition ${transition.code}.`);
  }
  const data = { ...input.instance.data, ...(input.eventData ?? {}) };
  const requirementResults = transition.requirements.map((requirement) => ({
    code: requirement.code,
    passed: requirementPasses(requirement, data),
    message: requirement.message,
  }));
  const failed = requirementResults.filter((item) => !item.passed);
  if (failed.length > 0) {
    throw new Error(
      `Workflow requirements failed: ${failed.map((item) => item.message).join("; ")}`,
    );
  }
  return {
    transition,
    previousState: transition.fromState,
    nextState: transition.toState,
    actions: [...transition.actions].sort((a, b) => a.sortOrder - b.sortOrder),
    requirementResults,
  };
}

export function validateWorkflowDefinition(definition: WorkflowDefinition): string[] {
  const errors: string[] = [];
  const stateCodes = new Set(definition.states.map((state) => state.code));
  if (!stateCodes.has(definition.initialState)) errors.push("Initial state is not declared.");
  const transitionCodes = new Set<string>();
  for (const transition of definition.transitions) {
    if (transitionCodes.has(transition.code))
      errors.push(`Duplicate transition code: ${transition.code}.`);
    transitionCodes.add(transition.code);
    if (!stateCodes.has(transition.fromState))
      errors.push(`Unknown from state: ${transition.fromState}.`);
    if (!stateCodes.has(transition.toState))
      errors.push(`Unknown to state: ${transition.toState}.`);
  }
  return errors;
}
