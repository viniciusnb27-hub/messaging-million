import { patientAuthRequest, patientDataRequest } from "@/lib/patient-auth-client";
import { PATIENT_TERMS_OF_USE } from "@/lib/patient-terms-of-use";

// Typed calls for the contract rules (fidelity, early-cancellation fine,
// post-paid billing acceptance). The database computes and records every
// value; the portal only shows them and sends the patient's confirmation.

export type PatientContractTerms = {
  contractId: string;
  planCode: string | null;
  status: "draft" | "active" | "suspended" | "cancelled" | "completed";
  billingMode: "PREPAID" | "POSTPAID";
  livesCount: number | null;
  monthlyAmountCents: number | null;
  fidelityMonths: number | null;
  fidelityStartsOn: string | null;
  fidelityEndsOn: string | null;
  termsVersionId: string | null;
  cancellation: {
    cancelledAt: string;
    /** Access, dependents included, lasts until here (end of the cycle already paid). */
    accessUntil: string;
    fineCents: number;
    remainingMonths: number;
    fineReason: PatientCancellationFineReason;
    /**
     * The Asaas subscription cancel: null when there was none to cancel,
     * PENDING until Eva confirms it, REVIEW when a person must check it.
     */
    providerCancellationStatus: "PENDING" | "CANCELLED" | "REVIEW" | null;
    /** The fine as a pending installment, paid by PIX in the Financeiro tab. */
    fineInstallment: PatientInstallment | null;
  } | null;
  /** Post-paid only: true until the company accepts the monthly billing. */
  billingAcceptanceRequired: boolean;
  billingAcceptedAt: string | null;
  /** Post-paid invoices: usage month M is due on the 5th business day of M+1. */
  invoices: Array<PatientInstallment & { usageMonth: string }>;
};

export type PatientInstallment = {
  installmentId: string;
  amountCents: number;
  dueDate: string;
  status: "pending" | "overdue" | "partial" | "paid" | "cancelled" | "refunded";
  /** The Asaas PIX page while the installment is open; null until Eva issues it. */
  paymentUrl: string | null;
};

export type PatientCancellationFineReason =
  | "NO_FIDELITY"
  | "FIDELITY_COMPLETED"
  | "WITHDRAWAL_PERIOD"
  | "LAST_CYCLE"
  | "EARLY_CANCELLATION";

export type PatientCancellationQuote = {
  contractId: string;
  asOf: string;
  fidelityMonths: number | null;
  fidelityStartsOn: string | null;
  fidelityEndsOn: string | null;
  monthsUsed: number;
  remainingMonths: number;
  monthlyAmountCents: number | null;
  fineBps: 3000;
  fineCents: number;
  fineReason: PatientCancellationFineReason;
  /** Send back unchanged to confirm exactly what was shown. */
  quoteSha256: string;
};

export type PatientCancellationResult = {
  status: "CANCELLED";
  contractId: string;
  cancelledAt: string;
  fineCents: number;
  remainingMonths: number;
  fineReason: PatientCancellationFineReason;
  accessUntil: string;
  fineInstallmentId: string | null;
  providerCancellationPending: boolean;
  replayed: boolean;
};

export type PatientBillingAcceptanceResult = {
  accepted: true;
  acceptedAt: string;
  contractId: string;
  firstInvoice: { installmentId: string; dueDate: string; amountCents: number };
  contractActivated: boolean;
  contractStatus: string;
  fidelityStartsOn: string | null;
  fidelityEndsOn: string | null;
};

/**
 * Error codes as the BFF returns them: quote_changed and terms_version_changed
 * (show the new quote or Terms again), operation_denied (refused, for example
 * a dependent or Terms not accepted), authentication_required, and
 * patient_operation_failed (anything else, including an RPC not deployed yet).
 */
export class PatientContractError extends Error {
  constructor(public readonly code: string) {
    super(code);
    this.name = "PatientContractError";
  }
}

function contractError(error: unknown) {
  return new PatientContractError(
    error instanceof Error ? error.message : "patient_operation_failed",
  );
}

async function write<T>(run: () => Promise<T>): Promise<T> {
  try {
    return await run();
  } catch (error) {
    throw contractError(error);
  }
}

// Reads resolve to null when the RPC is missing or fails (the BFF answers 400
// patient_operation_failed), so the Financeiro hides the section before this
// release is deployed. Refusals and expired sessions still throw.
async function read<T>(run: () => Promise<T>): Promise<T | null> {
  try {
    return await run();
  } catch (error) {
    const failure = contractError(error);
    if (failure.code === "patient_operation_failed") return null;
    throw failure;
  }
}

/** Contracts the caller bought. Dependents and company lives get an empty list. */
export async function fetchPatientContractTerms(): Promise<PatientContractTerms[] | null> {
  const result = await read(() =>
    patientDataRequest<{ contracts: PatientContractTerms[] }>(
      "rpc",
      "eva_patient_plan_contract_terms",
      {},
    ),
  );
  return result ? result.contracts : null;
}

export function fetchPatientCancellationQuote(contractId: string) {
  return read(() =>
    patientDataRequest<PatientCancellationQuote>("rpc", "eva_patient_plan_cancellation_quote", {
      p_contract_id: contractId,
    }),
  );
}

/**
 * Confirms the quote the patient saw. Rejects with code "quote_changed" when the
 * quote moved (for example, a new monthly cycle began): fetch and show it again.
 */
export function confirmPatientCancellation(quote: PatientCancellationQuote) {
  return write(() =>
    patientAuthRequest<PatientCancellationResult>("/plan/cancel", {
      contractId: quote.contractId,
      quoteSha256: quote.quoteSha256,
      confirmed: true,
    }),
  );
}

/**
 * The company's in-app billing acceptance: authorizes the monthly invoices of the
 * contract, activates it and issues the first, pro-rata one. Rejects
 * with code "terms_version_changed" when the Terms changed; the Terms gate then asks again.
 */
export function acceptPatientPostpaidBilling(contractId: string) {
  return write(() =>
    patientAuthRequest<PatientBillingAcceptanceResult>("/billing/accept", {
      contractId,
      termsVersionId: PATIENT_TERMS_OF_USE.versionId,
      accepted: true,
    }),
  );
}

export type PatientSalesProposalAcceptance = {
  proposalId: string;
  contractId: string;
  installmentId: string | null;
  billingMode: "PREPAID" | "POSTPAID";
  /** PAY: run the usual plan checkout with resume_contract_id; ACCEPT_BILLING: show the invoice acceptance. */
  next: "PAY" | "ACCEPT_BILLING" | "NONE";
  replayed: boolean;
};

/**
 * Accepts the seller's pre-assembled proposal under the current Terms and
 * creates the contract. The plan is confirmed only by the payment (prepaid)
 * or by the billing acceptance (post-paid) that follows.
 */
export function acceptPatientSalesProposal(proposalId: string) {
  return write(() =>
    patientDataRequest<PatientSalesProposalAcceptance>("rpc", "eva_patient_sales_proposal_accept", {
      p_proposal_id: proposalId,
      p_terms_version_id: PATIENT_TERMS_OF_USE.versionId,
    }),
  );
}

/** 30% of the monthly value per unused month, as the database computes it. */
export function patientCancellationFineCents(monthlyAmountCents: number, remainingMonths: number) {
  return Math.floor((monthlyAmountCents * remainingMonths * 3000 + 5000) / 10000);
}
