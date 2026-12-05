export type MobiMedicalLeadArchivePreview = {
  company: "MobiMedical";
  eligibleLeadCount: number;
  fingerprintSha256: string;
  mode: "DRY_RUN";
  reversible: true;
  externalEffects: false;
};

export type MobiMedicalLeadArchiveReceipt = {
  commandId: string;
  company: "MobiMedical";
  archivedLeadCount: number;
  fingerprintSha256: string;
  reversible: true;
  clinicalRecordsChanged: false;
  financialRecordsChanged: false;
  identityAndAuthChanged: false;
  contactPreferencesAndSuppressionsChanged: false;
  auditAndHistoryDeleted: false;
  externalEffects: false;
  replayed: boolean;
};

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

export function parseMobiMedicalLeadArchivePreview(
  value: unknown,
): MobiMedicalLeadArchivePreview | null {
  if (!isRecord(value)) return null;
  if (
    value.company !== "MobiMedical" ||
    !Number.isInteger(value.eligibleLeadCount) ||
    (value.eligibleLeadCount as number) < 0 ||
    typeof value.fingerprintSha256 !== "string" ||
    !/^[a-f0-9]{64}$/.test(value.fingerprintSha256) ||
    value.mode !== "DRY_RUN" ||
    value.reversible !== true ||
    value.externalEffects !== false
  ) {
    return null;
  }
  return value as MobiMedicalLeadArchivePreview;
}

export function parseMobiMedicalLeadArchiveReceipt(
  value: unknown,
): MobiMedicalLeadArchiveReceipt | null {
  if (!isRecord(value)) return null;
  if (
    typeof value.commandId !== "string" ||
    value.commandId.length === 0 ||
    value.company !== "MobiMedical" ||
    !Number.isInteger(value.archivedLeadCount) ||
    (value.archivedLeadCount as number) < 1 ||
    typeof value.fingerprintSha256 !== "string" ||
    !/^[a-f0-9]{64}$/.test(value.fingerprintSha256) ||
    value.reversible !== true ||
    value.clinicalRecordsChanged !== false ||
    value.financialRecordsChanged !== false ||
    value.identityAndAuthChanged !== false ||
    value.contactPreferencesAndSuppressionsChanged !== false ||
    value.auditAndHistoryDeleted !== false ||
    value.externalEffects !== false ||
    typeof value.replayed !== "boolean"
  ) {
    return null;
  }
  return value as MobiMedicalLeadArchiveReceipt;
}

export function isMobiMedicalArchiveConfirmationReady(input: {
  preview: MobiMedicalLeadArchivePreview | null;
  typedLeadCount: string;
  typedFingerprint: string;
  reason: string;
  acknowledged: boolean;
}) {
  const { preview, typedLeadCount, typedFingerprint, reason, acknowledged } = input;
  if (!preview || preview.eligibleLeadCount < 1 || preview.eligibleLeadCount > 10_000) return false;
  return (
    typedLeadCount.trim() === String(preview.eligibleLeadCount) &&
    typedFingerprint.trim() === preview.fingerprintSha256 &&
    reason.trim().length >= 8 &&
    reason.trim().length <= 240 &&
    acknowledged
  );
}

export function safeMobiMedicalArchiveError(error: unknown) {
  const message = isRecord(error) && typeof error.message === "string" ? error.message : "";
  if (message.includes("crm_lead_archive_snapshot_changed"))
    return "A base mudou desde a prévia. Gere uma prévia atualizada antes de tentar novamente.";
  if (message.includes("crm_lead_archive_already_executed"))
    return "Já existe um comando de arquivamento concluído para esta operação.";
  if (message.includes("crm_lead_archive_c_level_actor_required"))
    return "A sessão perdeu a autorização do EVA Flow. Entre novamente com a conta autorizada.";
  return "Não foi possível concluir a operação. A prévia e o lote foram preservados para conferência.";
}
