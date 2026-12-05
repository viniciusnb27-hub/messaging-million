export const CRIMINAL_BACKGROUND_CAPABILITY = "security.criminal_certificate.check" as const;
export const CRIMINAL_BACKGROUND_SOURCE = "PF_SINIC_CONECTA" as const;

export type CriminalBackgroundPurpose = "EVA_SECURITY_FUNNEL" | "FREEMOBI_PROVIDER_ONBOARDING";

export type CriminalCertificateResult =
  | "NADA_CONSTA"
  | "COMPARECIMENTO_PF"
  | "INDETERMINADO"
  | "ERRO_TEMPORARIO"
  | "NAO_AUTORIZADO";

export interface CriminalBackgroundRequest {
  tenantId: string;
  subjectRef: string;
  identityVaultRef: string;
  purpose: CriminalBackgroundPurpose;
  legalBasisRef: string;
  privacyNoticeEvidenceRef: string;
  requestedBy: string;
  requestedAt: string;
}

export interface CriminalBackgroundReceipt {
  capability: typeof CRIMINAL_BACKGROUND_CAPABILITY;
  source: typeof CRIMINAL_BACKGROUND_SOURCE;
  tenantId: string;
  subjectRef: string;
  purpose: CriminalBackgroundPurpose;
  result: CriminalCertificateResult;
  requestNumber: string | null;
  checkedAt: string;
  expiresAt: string | null;
  manualReviewRequired: true;
  automatedRejectionAllowed: false;
  warnings: string[];
}

const requiredReference = /^[A-Za-z0-9][A-Za-z0-9._:/-]{5,255}$/;

function assertReference(value: string, field: string): void {
  if (!requiredReference.test(value)) throw new Error(`invalid_${field}`);
}

export function validateCriminalBackgroundRequest(request: CriminalBackgroundRequest): void {
  assertReference(request.tenantId, "tenant_ref");
  assertReference(request.subjectRef, "subject_ref");
  assertReference(request.identityVaultRef, "identity_vault_ref");
  assertReference(request.legalBasisRef, "legal_basis_ref");
  assertReference(request.privacyNoticeEvidenceRef, "privacy_notice_evidence_ref");
  assertReference(request.requestedBy, "requester_ref");
  if (
    request.purpose !== "EVA_SECURITY_FUNNEL" &&
    request.purpose !== "FREEMOBI_PROVIDER_ONBOARDING"
  ) {
    throw new Error("invalid_purpose");
  }
  if (!Number.isFinite(Date.parse(request.requestedAt))) throw new Error("invalid_requested_at");
}

export function classifyPfCertificateMessage(message: string): CriminalCertificateResult {
  const normalized = message
    .normalize("NFKD")
    .replace(/[\u0300-\u036f]/g, "")
    .toUpperCase();
  if (normalized.includes("NADA CONSTA")) return "NADA_CONSTA";
  if (
    normalized.includes("COMPARECER A UMA UNIDADE DA POLICIA FEDERAL") ||
    normalized.includes("DIRIJA-SE A UMA UNIDADE DA POLICIA FEDERAL")
  ) {
    return "COMPARECIMENTO_PF";
  }
  return "INDETERMINADO";
}

export function certificateExpiresAt(checkedAt: string): string {
  const issued = new Date(checkedAt);
  if (!Number.isFinite(issued.getTime())) throw new Error("invalid_checked_at");
  issued.setUTCDate(issued.getUTCDate() + 90);
  return issued.toISOString();
}

export function createCriminalBackgroundReceipt(input: {
  tenantId: string;
  subjectRef: string;
  purpose: CriminalBackgroundPurpose;
  result: CriminalCertificateResult;
  requestNumber?: string | null;
  checkedAt: string;
}): CriminalBackgroundReceipt {
  assertReference(input.tenantId, "tenant_ref");
  assertReference(input.subjectRef, "subject_ref");
  const expiresAt = input.result === "NADA_CONSTA" ? certificateExpiresAt(input.checkedAt) : null;
  const warnings = [
    "human_review_required",
    "not_identity_or_general_idoneity_proof",
    "no_automated_rejection",
  ];
  if (input.result === "COMPARECIMENTO_PF") warnings.push("pf_in_person_confirmation_required");
  if (input.result !== "NADA_CONSTA") warnings.push("result_must_not_be_interpreted_as_conviction");
  return {
    capability: CRIMINAL_BACKGROUND_CAPABILITY,
    source: CRIMINAL_BACKGROUND_SOURCE,
    tenantId: input.tenantId,
    subjectRef: input.subjectRef,
    purpose: input.purpose,
    result: input.result,
    requestNumber: input.requestNumber?.trim() || null,
    checkedAt: new Date(input.checkedAt).toISOString(),
    expiresAt,
    manualReviewRequired: true,
    automatedRejectionAllowed: false,
    warnings,
  };
}
