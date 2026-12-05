import { patientDataRequest } from "@/lib/patient-auth-client";
import { PatientContractError } from "@/lib/patient-contract-client";

// Typed calls for the lives of a post-paid company contract. Only the contract
// buyer (the company responsible) reaches them; the database keeps the CPF as a
// hash and the last two digits, enforces the contract's number of lives and
// decides every life's access. Each listed person links their own life by
// signing in to the portal with that CPF (the automatic dependent claim).

export type PatientPostpaidLives = {
  contractId: string;
  livesCount: number;
  livesUsed: number;
  /** False before the billing acceptance and after a cancellation: no new lives. */
  open: boolean;
  lives: Array<{
    lifeId: string;
    /** "***.***.***-25": the database never returns the full CPF. */
    cpfMasked: string;
    /** True once the person signed in with this CPF. */
    linked: boolean;
    addedAt: string;
  }>;
};

function contractError(error: unknown) {
  return new PatientContractError(
    error instanceof Error ? error.message : "patient_operation_failed",
  );
}

/** Resolves null while the RPC is not deployed (the BFF answers patient_operation_failed). */
export async function fetchPatientPostpaidLives(
  contractId: string,
): Promise<PatientPostpaidLives | null> {
  try {
    return await patientDataRequest<PatientPostpaidLives>("rpc", "eva_patient_postpaid_lives", {
      p_contract_id: contractId,
    });
  } catch (error) {
    const failure = contractError(error);
    if (failure.code === "patient_operation_failed") return null;
    throw failure;
  }
}

/**
 * Lists one life by CPF (with or without punctuation) and mobile phone (required, as for any
 * dependent; it may be the holder's). Listing the same CPF again returns the same roster and
 * updates the phone. Rejects when the CPF or the phone is invalid, the contract is full,
 * or it does not take lives (not accepted yet, or cancelled).
 */
export async function addPatientPostpaidLife(contractId: string, cpf: string, phone: string) {
  try {
    return await patientDataRequest<PatientPostpaidLives>("rpc", "eva_patient_postpaid_life_add", {
      p_contract_id: contractId,
      p_cpf: cpf,
      p_phone: phone,
    });
  } catch (error) {
    throw contractError(error);
  }
}

/** Removes a life now: that person loses PA access and is inactivated in LSX. */
export async function removePatientPostpaidLife(contractId: string, lifeId: string) {
  try {
    return await patientDataRequest<PatientPostpaidLives>(
      "rpc",
      "eva_patient_postpaid_life_remove",
      { p_contract_id: contractId, p_life_id: lifeId },
    );
  } catch (error) {
    throw contractError(error);
  }
}
