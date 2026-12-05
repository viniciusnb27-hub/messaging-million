import type { EvaManagementDre } from "@/lib/eva/v11/read-models";

export type EvaFranchiseBiSummary = {
  finance: { dre: EvaManagementDre; franchiseShareBasisStatus?: string | null };
  customers: {
    customers: Array<{
      customerId: string;
      contractId: string | null;
      contractNumber: string | null;
      contractStatus: string | null;
      grossAmountCents: number | null;
      receivedNetCents?: number | null;
    }>;
  };
  forecast30d: {
    days: number;
    expectedInflowCents: number;
    expectedPayablesCents: number;
    expectedDebtServiceCents: number;
    netForecastCents: number;
  };
  budget: {
    budgetCents: number;
    actualCents: number;
    varianceCents: number;
    variancePercent: number;
  };
  calculatedAt?: string;
};

export function isFranchiseBiSummary(value: unknown): value is EvaFranchiseBiSummary {
  const data = value as EvaFranchiseBiSummary | null;
  return Boolean(
    data &&
    data.finance?.dre &&
    Array.isArray(data.customers?.customers) &&
    typeof data.forecast30d?.netForecastCents === "number" &&
    typeof data.budget?.budgetCents === "number",
  );
}

export type EvaFranchiseManagementRow = {
  id: string;
  code: string | null;
  name: string;
  unitType: string;
  consolidationMode: string | null;
  supervisorUserId: string | null;
  franchiseOwnerUserId: string | null;
  customerCount: number;
};

export function normalizeFranchiseManagementSummary(value: unknown) {
  const data = value as {
    franchises?: unknown;
    franchiseShareBasisStatus?: string | null;
  } | null;
  if (!data || !Array.isArray(data.franchises)) return null;
  return {
    franchises: data.franchises as EvaFranchiseManagementRow[],
    shareBasisStatus: data.franchiseShareBasisStatus ?? null,
  };
}
