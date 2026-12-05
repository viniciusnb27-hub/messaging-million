export type EvaTeamUnit = {
  id: string;
  code: string | null;
  name: string;
  unitType: string | null;
  parentUnitId: string | null;
  active: boolean;
};

export type EvaTeamPerson = {
  positionId: string;
  userId: string;
  name: string;
  email: string | null;
  positionKey: string | null;
  title: string | null;
  unitId: string | null;
  reportsToPositionId: string | null;
  primary: boolean;
  active: boolean;
};

export type EvaTeamManagementSummary = {
  units: EvaTeamUnit[];
  people: EvaTeamPerson[];
};

export type EvaTeamManagementView = {
  units: Array<EvaTeamUnit & { peopleCount: number }>;
  people: Array<EvaTeamPerson & { unitName: string; managerName: string | null }>;
  metrics: {
    activeUnits: number;
    /** Pessoas diferentes com cargo vigente: quem tem dois cargos conta uma vez. */
    activePeople: number;
    /** Cargos vigentes (uma pessoa pode ter mais de um). */
    activePositions: number;
    leadershipPositions: number;
    unassignedPeople: number;
  };
};

function readString(value: unknown): string | null {
  return typeof value === "string" && value.trim() ? value : null;
}

function readBoolean(value: unknown): boolean {
  return value === true;
}

function asRecords(value: unknown): Record<string, unknown>[] {
  return Array.isArray(value)
    ? value.filter(
        (item): item is Record<string, unknown> => Boolean(item) && typeof item === "object",
      )
    : [];
}

export function normalizeTeamManagementSummary(value: unknown): EvaTeamManagementSummary {
  const summary = value && typeof value === "object" ? (value as Record<string, unknown>) : {};

  return {
    units: asRecords(summary.units)
      .map((unit) => ({
        id: readString(unit.id),
        code: readString(unit.code),
        name: readString(unit.name),
        unitType: readString(unit.unitType),
        parentUnitId: readString(unit.parentUnitId),
        active: readBoolean(unit.active),
      }))
      .filter((unit): unit is EvaTeamUnit => Boolean(unit.id && unit.name)),
    people: asRecords(summary.people)
      .map((person) => ({
        positionId: readString(person.positionId),
        userId: readString(person.userId),
        name: readString(person.name),
        email: readString(person.email),
        positionKey: readString(person.positionKey),
        title: readString(person.title),
        unitId: readString(person.unitId),
        reportsToPositionId: readString(person.reportsToPositionId),
        primary: readBoolean(person.primary),
        active: readBoolean(person.active),
      }))
      .filter((person): person is EvaTeamPerson =>
        Boolean(person.positionId && person.userId && person.name),
      ),
  };
}

const UNIT_TYPE_LABELS: Record<string, string> = {
  company: "Empresa",
  department: "Departamento",
  business_unit: "Unidade de negócio",
  franchise: "Revenda",
  team: "Equipe",
};

/** The owner reads a kind of unit, never the internal type or code. */
export function teamUnitTypeLabel(unitType: string | null) {
  return (unitType && UNIT_TYPE_LABELS[unitType]) || "Unidade";
}

export function buildTeamManagementView(summary: EvaTeamManagementSummary): EvaTeamManagementView {
  const activeUnits = summary.units.filter((unit) => unit.active);
  const activePeople = summary.people.filter((person) => person.active);
  const unitNames = new Map(activeUnits.map((unit) => [unit.id, unit.name]));
  const peopleByPosition = new Map(activePeople.map((person) => [person.positionId, person]));
  const leadershipPositionIds = new Set(
    activePeople.flatMap((person) =>
      person.reportsToPositionId ? [person.reportsToPositionId] : [],
    ),
  );

  return {
    units: activeUnits.map((unit) => ({
      ...unit,
      unitType: teamUnitTypeLabel(unit.unitType),
      code: null,
      peopleCount: new Set(
        activePeople.filter((person) => person.unitId === unit.id).map((person) => person.userId),
      ).size,
    })),
    people: activePeople.map((person) => ({
      ...person,
      unitName: person.unitId
        ? (unitNames.get(person.unitId) ?? "Unidade não encontrada")
        : "Sem unidade",
      managerName: person.reportsToPositionId
        ? (peopleByPosition.get(person.reportsToPositionId)?.name ?? "Posição não encontrada")
        : null,
    })),
    metrics: {
      activeUnits: activeUnits.length,
      activePeople: new Set(activePeople.map((person) => person.userId)).size,
      activePositions: activePeople.length,
      leadershipPositions: leadershipPositionIds.size,
      unassignedPeople: new Set(
        activePeople.filter((person) => !person.unitId).map((person) => person.userId),
      ).size,
    },
  };
}
