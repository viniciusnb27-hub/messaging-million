export type EvaGoalAssignment = {
  ownerType: string;
  ownerId: string;
  metricKey: string;
  targetCents: number;
  rampPercent: number;
  effectiveTargetCents: number;
};

export type EvaGoalsSummary = {
  periodMonth: string | null;
  assignments: EvaGoalAssignment[];
};

export type EvaGoalsMetricSummary = {
  metricKey: string;
  assignmentCount: number;
  ownerCount: number;
  targetCents: number;
  effectiveTargetCents: number;
};

export type EvaGoalsOwnerTypeSummary = {
  ownerType: string;
  assignmentCount: number;
  ownerCount: number;
  targetCents: number;
  effectiveTargetCents: number;
};

export type EvaGoalsView = {
  metrics: {
    assignmentCount: number;
    ownerCount: number;
    targetCents: number;
    effectiveTargetCents: number;
    averageRampPercent: number;
  };
  byMetric: EvaGoalsMetricSummary[];
  byOwnerType: EvaGoalsOwnerTypeSummary[];
};

type GoalAggregate = {
  assignmentCount: number;
  ownerCount: number;
  targetCents: number;
  effectiveTargetCents: number;
};

function readString(value: unknown): string | null {
  return typeof value === "string" && value.trim() ? value : null;
}

function readNonNegativeNumber(value: unknown): number | null {
  return typeof value === "number" && Number.isFinite(value) && value >= 0 ? value : null;
}

function asRecords(value: unknown): Record<string, unknown>[] {
  return Array.isArray(value)
    ? value.filter(
        (item): item is Record<string, unknown> => Boolean(item) && typeof item === "object",
      )
    : [];
}

export function normalizeGoalsSummary(value: unknown): EvaGoalsSummary {
  const summary = value && typeof value === "object" ? (value as Record<string, unknown>) : {};

  return {
    periodMonth: readString(summary.periodMonth),
    assignments: asRecords(summary.assignments)
      .map((assignment) => {
        const ownerType = readString(assignment.ownerType);
        const ownerId = readString(assignment.ownerId);
        const metricKey = readString(assignment.metricKey);
        const targetCents = readNonNegativeNumber(assignment.targetCents);
        const rampPercent = readNonNegativeNumber(assignment.rampPercent);
        const effectiveTargetCents = readNonNegativeNumber(assignment.effectiveTargetCents);

        if (
          !ownerType ||
          !ownerId ||
          !metricKey ||
          targetCents === null ||
          rampPercent === null ||
          effectiveTargetCents === null
        ) {
          return null;
        }

        return { ownerType, ownerId, metricKey, targetCents, rampPercent, effectiveTargetCents };
      })
      .filter((assignment): assignment is EvaGoalAssignment => assignment !== null),
  };
}

function summarizeAssignments<T extends GoalAggregate>(
  assignments: EvaGoalAssignment[],
  keyFor: (assignment: EvaGoalAssignment) => string,
  create: (assignment: EvaGoalAssignment) => T,
  compare: (a: T, b: T) => number,
): T[] {
  const summaries = new Map<string, T>();
  const owners = new Map<string, Set<string>>();

  for (const assignment of assignments) {
    const key = keyFor(assignment);
    const current = summaries.get(key) ?? create(assignment);
    current.assignmentCount += 1;
    current.targetCents += assignment.targetCents;
    current.effectiveTargetCents += assignment.effectiveTargetCents;
    summaries.set(key, current);

    const ownerIds = owners.get(key) ?? new Set<string>();
    ownerIds.add(`${assignment.ownerType}:${assignment.ownerId}`);
    owners.set(key, ownerIds);
  }

  return [...summaries.entries()]
    .map(([key, summary]) => ({ ...summary, ownerCount: owners.get(key)?.size ?? 0 }))
    .sort(compare);
}

export function buildGoalsView(summary: EvaGoalsSummary): EvaGoalsView {
  const assignmentCount = summary.assignments.length;
  const targetCents = summary.assignments.reduce(
    (total, assignment) => total + assignment.targetCents,
    0,
  );
  const effectiveTargetCents = summary.assignments.reduce(
    (total, assignment) => total + assignment.effectiveTargetCents,
    0,
  );

  return {
    metrics: {
      assignmentCount,
      ownerCount: new Set(
        summary.assignments.map((assignment) => `${assignment.ownerType}:${assignment.ownerId}`),
      ).size,
      targetCents,
      effectiveTargetCents,
      averageRampPercent:
        assignmentCount > 0
          ? summary.assignments.reduce((total, assignment) => total + assignment.rampPercent, 0) /
            assignmentCount
          : 0,
    },
    byMetric: summarizeAssignments(
      summary.assignments,
      (assignment) => assignment.metricKey,
      (assignment) => ({
        metricKey: assignment.metricKey,
        assignmentCount: 0,
        ownerCount: 0,
        targetCents: 0,
        effectiveTargetCents: 0,
      }),
      (a, b) => a.metricKey.localeCompare(b.metricKey, "pt-BR"),
    ),
    byOwnerType: summarizeAssignments(
      summary.assignments,
      (assignment) => assignment.ownerType,
      (assignment) => ({
        ownerType: assignment.ownerType,
        assignmentCount: 0,
        ownerCount: 0,
        targetCents: 0,
        effectiveTargetCents: 0,
      }),
      (a, b) => a.ownerType.localeCompare(b.ownerType, "pt-BR"),
    ),
  };
}

/** Meta da empresa comparada com a receita líquida do mês (DRE) na Visão geral. */
export const NET_REVENUE_GOAL_METRIC = "net_revenue";

const GOAL_KEY_LABELS: Record<string, string> = {
  new_paid_mrr: "Receita recorrente nova (paga)",
  [NET_REVENUE_GOAL_METRIC]: "Receita líquida do mês",
};

/** Meta de receita líquida do mês da empresa (soma do que está cadastrado); null quando não há. */
export function netRevenueGoalTarget(summary: EvaGoalsSummary | null | undefined): number | null {
  if (!summary) return null;
  const metric = buildGoalsView(summary).byMetric.find(
    (item) => item.metricKey === NET_REVENUE_GOAL_METRIC,
  );
  return metric && metric.effectiveTargetCents > 0 ? metric.effectiveTargetCents : null;
}

/** Nome do indicador como o dono lê: em português, nunca o código do banco. */
export function formatGoalKey(value: string) {
  return (
    GOAL_KEY_LABELS[value] ??
    value.replace(/[_-]+/g, " ").replace(/\b\w/g, (letter) => letter.toUpperCase())
  );
}

export function formatGoalOwnerType(value: string) {
  const labels: Record<string, string> = {
    seller: "Vendedores",
    supervisor: "Supervisão",
    team: "Equipes",
    business_unit: "Unidades",
    franchise: "Franquias",
    company: "Empresa",
  };

  return labels[value] ?? formatGoalKey(value);
}
