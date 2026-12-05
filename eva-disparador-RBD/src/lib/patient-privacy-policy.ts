import { PATIENT_PRIVACY_POLICY_MARKDOWN } from "./patient-privacy-policy-content";

/**
 * The single Privacy Policy version the patient portal ships. The database
 * registry (private.eva_patient_privacy_policy_versions) must hold the same id
 * and SHA-256: the accept RPC refuses any other pair, and
 * tests/unit/patient-privacy-policy.test.ts checks the hash and the migration.
 */
export const PATIENT_PRIVACY_POLICY = {
  versionId: "portal-paciente-privacidade-v4",
  effectiveAt: "2026-10-26T00:00:00-03:00",
  contentSha256: "2866fc7b853357a8824059e921fca1ae24197f9332469122d1c93140869696e2",
  markdown: PATIENT_PRIVACY_POLICY_MARKDOWN,
} as const;

export type PatientPrivacyPolicyStatus = {
  accepted: boolean;
  versionId: string | null;
  contentSha256: string | null;
  acceptedAt?: string | null;
};

export const PATIENT_PRIVACY_POLICY_PATH = "/privacidade";

/** True only when the server-side current version is the one this build shows. */
export function patientPrivacyPolicyMatchesServer(status: PatientPrivacyPolicyStatus | undefined) {
  return (
    status?.versionId === PATIENT_PRIVACY_POLICY.versionId &&
    status.contentSha256 === PATIENT_PRIVACY_POLICY.contentSha256
  );
}
