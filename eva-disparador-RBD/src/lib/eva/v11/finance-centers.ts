export type EvaFinanceCenterKind = "cost" | "profit" | "other";

export type EvaFinanceCentersSummary = {
  centers?: Array<{
    id?: unknown;
    kind?: unknown;
    code?: unknown;
    name?: unknown;
    parentCenterId?: unknown;
    businessUnitId?: unknown;
    active?: unknown;
  }>;
};

export type FinanceCenterViewModel = {
  id: string;
  kind: EvaFinanceCenterKind;
  kindLabel: string;
  code: string;
  name: string;
  parentCenterId: string | null;
  businessUnitId: string | null;
  active: boolean;
};

export type FinanceCentersViewModel = {
  centers: FinanceCenterViewModel[];
  activeCount: number;
  costCenterCount: number;
  profitCenterCount: number;
  linkedBusinessUnitCount: number;
};

function readString(value: unknown) {
  return typeof value === "string" && value.trim() ? value.trim() : null;
}

function toKind(value: unknown): EvaFinanceCenterKind {
  const kind = readString(value)?.toLowerCase();
  if (kind === "cost") return "cost";
  if (kind === "profit") return "profit";
  return "other";
}

function getKindLabel(kind: EvaFinanceCenterKind) {
  if (kind === "cost") return "Centro de custo";
  if (kind === "profit") return "Centro de resultado";
  return "Centro financeiro";
}

export function normalizeEvaFinanceCentersSummary(
  summary: EvaFinanceCentersSummary | null | undefined,
): FinanceCentersViewModel {
  const seenIds = new Set<string>();
  const rawCenters = Array.isArray(summary?.centers) ? summary.centers : [];
  const centers = rawCenters
    .flatMap((center): FinanceCenterViewModel[] => {
      const id = readString(center.id);
      if (!id || seenIds.has(id)) return [];
      seenIds.add(id);

      const kind = toKind(center.kind);
      return [
        {
          id,
          kind,
          kindLabel: getKindLabel(kind),
          code: readString(center.code) ?? "Sem codigo",
          name: readString(center.name) ?? "Centro sem nome",
          parentCenterId: readString(center.parentCenterId),
          businessUnitId: readString(center.businessUnitId),
          active: center.active === true,
        },
      ];
    })
    .sort((left, right) => {
      const kindOrder = { cost: 0, profit: 1, other: 2 };
      const kindDifference = kindOrder[left.kind] - kindOrder[right.kind];
      return (
        kindDifference || left.code.localeCompare(right.code) || left.name.localeCompare(right.name)
      );
    });

  return {
    centers,
    activeCount: centers.filter((center) => center.active).length,
    costCenterCount: centers.filter((center) => center.kind === "cost").length,
    profitCenterCount: centers.filter((center) => center.kind === "profit").length,
    linkedBusinessUnitCount: new Set(
      centers.flatMap((center) => (center.businessUnitId ? [center.businessUnitId] : [])),
    ).size,
  };
}
