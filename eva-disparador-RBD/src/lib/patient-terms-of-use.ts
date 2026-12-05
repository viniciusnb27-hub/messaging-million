import { PATIENT_TERMS_OF_USE_MARKDOWN } from "./patient-terms-of-use-content";

/**
 * The single Terms of Use version the patient portal ships. The database
 * registry (private.eva_patient_terms_versions) must hold the same id and
 * SHA-256: the accept RPC refuses any other pair, contracting is refused until
 * this version is accepted, and tests/unit/patient-terms-of-use.test.ts checks
 * the hash and the migration.
 */
export const PATIENT_TERMS_OF_USE = {
  versionId: "portal-paciente-termos-v3",
  effectiveAt: "2026-10-26T00:00:00-03:00",
  contentSha256: "0f484338e3817b9156027f263e003811b436ef698f680552e84e661dcdf22295",
  markdown: PATIENT_TERMS_OF_USE_MARKDOWN,
} as const;

export type PatientTermsOfUseStatus = {
  accepted: boolean;
  versionId: string | null;
  contentSha256: string | null;
  acceptedAt?: string | null;
};

export const PATIENT_TERMS_OF_USE_PATH = "/termos";

/** True only when the server-side current version is the one this build shows. */
export function patientTermsOfUseMatchesServer(status: PatientTermsOfUseStatus | undefined) {
  return (
    status?.versionId === PATIENT_TERMS_OF_USE.versionId &&
    status.contentSha256 === PATIENT_TERMS_OF_USE.contentSha256
  );
}
