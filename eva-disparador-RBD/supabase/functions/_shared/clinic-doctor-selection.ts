export type ClinicDoctorCandidate = {
  id: string | number;
  is_real?: boolean;
};

export class ClinicDoctorSelectionError extends Error {
  constructor() {
    super("Selected doctor is not available for this slot.");
    this.name = "ClinicDoctorSelectionError";
  }
}

/**
 * A doctor identifier is only meaningful in the provider's current slot listing.
 * No selection keeps the provider's existing auto-assignment behavior.
 */
export function resolveClinicDoctorSelection(
  requestedDoctor: string | null | undefined,
  candidates: readonly ClinicDoctorCandidate[],
): { doctor_id: string | number; is_real_doctor: boolean } | undefined {
  const requested = String(requestedDoctor ?? "").trim();
  if (!requested) return undefined;
  const matches = candidates.filter(
    (candidate) => String(candidate?.id ?? "").trim() === requested,
  );
  if (matches.length !== 1 || typeof matches[0].is_real !== "boolean") {
    throw new ClinicDoctorSelectionError();
  }
  return { doctor_id: matches[0].id, is_real_doctor: matches[0].is_real };
}
