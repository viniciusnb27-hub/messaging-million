export const SHADOW_WORKFLOW_STEP_KINDS = [
  "read",
  "classify",
  "propose",
  "handoff_proposal",
] as const;

export type ShadowWorkflowStepKind = (typeof SHADOW_WORKFLOW_STEP_KINDS)[number];

export type ShadowWorkflowStep = {
  id: string;
  kind: ShadowWorkflowStepKind;
  label?: string;
};

export type ShadowWorkflowDefinition = {
  steps: ShadowWorkflowStep[];
};

export type WorkflowDefinitionValidation =
  | { ok: true; definition: ShadowWorkflowDefinition }
  | { ok: false; error: string };

const STEP_ID = /^[a-z][a-z0-9_-]{0,63}$/;

function isRecord(value: unknown): value is Record<string, unknown> {
  return Boolean(value) && typeof value === "object" && !Array.isArray(value);
}

export function validateShadowWorkflowDefinition(value: unknown): WorkflowDefinitionValidation {
  if (!isRecord(value) || !Array.isArray(value.steps)) {
    return { ok: false, error: 'A definição exige um array "steps".' };
  }
  if (value.steps.length === 0 || value.steps.length > 20) {
    return { ok: false, error: "Use entre 1 e 20 passos em modo Shadow." };
  }

  const seen = new Set<string>();
  const steps: ShadowWorkflowStep[] = [];
  for (const rawStep of value.steps) {
    if (!isRecord(rawStep) || typeof rawStep.id !== "string" || typeof rawStep.kind !== "string") {
      return { ok: false, error: "Cada passo exige id e kind." };
    }
    if (!STEP_ID.test(rawStep.id) || seen.has(rawStep.id)) {
      return { ok: false, error: "Cada passo precisa de um id único e seguro." };
    }
    if (!SHADOW_WORKFLOW_STEP_KINDS.includes(rawStep.kind as ShadowWorkflowStepKind)) {
      return {
        ok: false,
        error: "O modo Shadow aceita somente passos read/classify/propose/handoff_proposal.",
      };
    }
    if (rawStep.label !== undefined && typeof rawStep.label !== "string") {
      return { ok: false, error: "O rótulo de um passo deve ser texto." };
    }
    seen.add(rawStep.id);
    steps.push({
      id: rawStep.id,
      kind: rawStep.kind as ShadowWorkflowStepKind,
      ...(typeof rawStep.label === "string" ? { label: rawStep.label.slice(0, 120) } : {}),
    });
  }

  return { ok: true, definition: { steps } };
}

export function parseShadowWorkflowDefinition(source: string): WorkflowDefinitionValidation {
  try {
    return validateShadowWorkflowDefinition(JSON.parse(source));
  } catch {
    return { ok: false, error: "A definição precisa ser JSON válido." };
  }
}

export function summarizeShadowWorkflowDiff(
  previous: Record<string, unknown> | null | undefined,
  next: ShadowWorkflowDefinition,
) {
  const previousValidation = validateShadowWorkflowDefinition(previous);
  const previousSteps = previousValidation.ok ? previousValidation.definition.steps : [];
  const previousById = new Map(previousSteps.map((step) => [step.id, step]));
  const nextById = new Map(next.steps.map((step) => [step.id, step]));

  return {
    added: next.steps.filter((step) => !previousById.has(step.id)).map((step) => step.id),
    removed: previousSteps.filter((step) => !nextById.has(step.id)).map((step) => step.id),
    changed: next.steps
      .filter((step) => {
        const prior = previousById.get(step.id);
        return prior && (prior.kind !== step.kind || prior.label !== step.label);
      })
      .map((step) => step.id),
    externalEffects: false as const,
  };
}

export function buildShadowWorkflowSimulation(definition: ShadowWorkflowDefinition) {
  return {
    mode: "SHADOW" as const,
    externalEffects: false as const,
    steps: definition.steps.map((step, index) => ({
      ...step,
      order: index + 1,
      expectedOutcome: "observed_only",
    })),
  };
}
