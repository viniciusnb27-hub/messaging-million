export type EvaFranchiseUnitSummary = {
  unit: {
    id: string;
    code: string | null;
    name: string;
    unitType: string | null;
    consolidationMode: string | null;
    ownershipPercent: number | null;
    externalShareBps: number | null;
  };
  team: Array<{ userId: string; name: string; active: boolean }>;
  customers: {
    total: number;
    activeContracts: number;
    grossContractedCents: number;
  };
  share: {
    accruedCents: number;
    paidCents: number;
  };
};

export type EvaFranchiseUnitView = EvaFranchiseUnitSummary & {
  sharePendingCents: number;
  activeTeam: Array<{ userId: string; name: string; active: boolean }>;
};

type JsonRecord = Record<string, unknown>;

function asRecord(value: unknown): JsonRecord {
  return value && typeof value === "object" && !Array.isArray(value) ? (value as JsonRecord) : {};
}

function readString(value: unknown): string | null {
  return typeof value === "string" && value.trim() ? value : null;
}

function readNumber(value: unknown): number {
  return typeof value === "number" && Number.isFinite(value) ? value : 0;
}

function readNullableNumber(value: unknown): number | null {
  return typeof value === "number" && Number.isFinite(value) ? value : null;
}

export function normalizeFranchiseUnitSummary(value: unknown): EvaFranchiseUnitSummary | null {
  const summary = asRecord(value);
  const unit = asRecord(summary.unit);
  const id = readString(unit.id);
  const name = readString(unit.name);
  if (!id || !name) return null;

  const team = Array.isArray(summary.team)
    ? summary.team
        .map((member) => {
          const row = asRecord(member);
          const userId = readString(row.userId);
          const memberName = readString(row.name);
          return userId && memberName
            ? { userId, name: memberName, active: row.active === true }
            : null;
        })
        .filter(
          (member): member is { userId: string; name: string; active: boolean } => member !== null,
        )
    : [];
  const customers = asRecord(summary.customers);
  const share = asRecord(summary.share);

  return {
    unit: {
      id,
      code: readString(unit.code),
      name,
      unitType: readString(unit.unitType),
      consolidationMode: readString(unit.consolidationMode),
      ownershipPercent: readNullableNumber(unit.ownershipPercent),
      externalShareBps: readNullableNumber(unit.externalShareBps),
    },
    team,
    customers: {
      total: Math.max(readNumber(customers.total), 0),
      activeContracts: Math.max(readNumber(customers.activeContracts), 0),
      grossContractedCents: Math.max(readNumber(customers.grossContractedCents), 0),
    },
    share: {
      accruedCents: Math.max(readNumber(share.accruedCents), 0),
      paidCents: Math.max(readNumber(share.paidCents), 0),
    },
  };
}

export function buildFranchiseUnitView(summary: EvaFranchiseUnitSummary): EvaFranchiseUnitView {
  return {
    ...summary,
    activeTeam: summary.team.filter((member) => member.active),
    sharePendingCents: Math.max(summary.share.accruedCents - summary.share.paidCents, 0),
  };
}
