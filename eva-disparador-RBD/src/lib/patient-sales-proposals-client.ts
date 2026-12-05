import { patientDataRequest } from "@/lib/patient-auth-client";

// The seller's pre-assembled proposals for the logged-in patient (holder CPF
// match on the server). Expired proposals never come back. Accepting one is
// acceptPatientSalesProposal in patient-contract-client.ts.

export type PatientSalesProposal = {
  proposalId: string;
  customerKind: "PERSON" | "COMPANY";
  planCode: string;
  lives: number;
  unitAmountCents: number;
  monthlyAmountCents: number;
  billingMode: "PREPAID" | "POSTPAID";
  nr1Interest: boolean;
  companyLegalName: string | null;
  companyCnpjMasked: string | null;
  status: "SENT" | "ACCEPTED";
  validUntil: string;
  createdAt?: string | null;
  sellerFirstName?: string | null;
};

function validProposal(value: unknown): value is PatientSalesProposal {
  if (!value || typeof value !== "object") return false;
  const p = value as PatientSalesProposal;
  return (
    typeof p.proposalId === "string" &&
    (p.customerKind === "PERSON" || p.customerKind === "COMPANY") &&
    typeof p.planCode === "string" &&
    Number.isSafeInteger(p.lives) &&
    p.lives >= 1 &&
    Number.isSafeInteger(p.monthlyAmountCents) &&
    p.monthlyAmountCents > 0 &&
    (p.billingMode === "PREPAID" || p.billingMode === "POSTPAID") &&
    (p.status === "SENT" || p.status === "ACCEPTED") &&
    typeof p.validUntil === "string"
  );
}

/**
 * Resolves to null when the RPC is not deployed yet or fails (the BFF answers
 * patient_operation_failed), so the Financeiro simply hides the section.
 */
export async function fetchPatientSalesProposals(): Promise<PatientSalesProposal[] | null> {
  try {
    const result = await patientDataRequest<{ proposals?: unknown }>(
      "rpc",
      "eva_patient_sales_proposals",
      {},
    );
    if (!result || !Array.isArray(result.proposals)) return null;
    return result.proposals.filter(validProposal);
  } catch (error) {
    if (error instanceof Error && error.message === "patient_operation_failed") return null;
    throw error;
  }
}
