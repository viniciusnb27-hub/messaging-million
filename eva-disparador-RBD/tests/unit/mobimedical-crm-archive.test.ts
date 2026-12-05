import { describe, expect, it } from "vitest";
import {
  isMobiMedicalArchiveConfirmationReady,
  parseMobiMedicalLeadArchivePreview,
  parseMobiMedicalLeadArchiveReceipt,
  safeMobiMedicalArchiveError,
} from "@/lib/eva/mobimedical-crm-archive";

const fingerprint = "a".repeat(64);
const preview = parseMobiMedicalLeadArchivePreview({
  company: "MobiMedical",
  eligibleLeadCount: 7,
  fingerprintSha256: fingerprint,
  mode: "DRY_RUN",
  reversible: true,
  externalEffects: false,
});

describe("MobiMedical CRM archive safeguards", () => {
  it("accepts only the minimal validated preview contract", () => {
    expect(preview?.eligibleLeadCount).toBe(7);
    expect(parseMobiMedicalLeadArchivePreview({ ...preview, mode: "EXECUTE" })).toBeNull();
    expect(parseMobiMedicalLeadArchivePreview({ ...preview, fingerprintSha256: "pii" })).toBeNull();
    expect(parseMobiMedicalLeadArchivePreview({ ...preview, externalEffects: true })).toBeNull();
  });

  it("requires the exact count and fingerprint, a reason, and explicit acknowledgement", () => {
    const valid = {
      preview,
      typedLeadCount: "7",
      typedFingerprint: fingerprint,
      reason: "Reset controlado de teste",
      acknowledged: true,
    };
    expect(isMobiMedicalArchiveConfirmationReady(valid)).toBe(true);
    expect(isMobiMedicalArchiveConfirmationReady({ ...valid, typedLeadCount: "8" })).toBe(false);
    expect(
      isMobiMedicalArchiveConfirmationReady({ ...valid, typedFingerprint: "b".repeat(64) }),
    ).toBe(false);
    expect(isMobiMedicalArchiveConfirmationReady({ ...valid, acknowledged: false })).toBe(false);
    expect(isMobiMedicalArchiveConfirmationReady({ ...valid, reason: "teste" })).toBe(false);
    expect(isMobiMedicalArchiveConfirmationReady({ ...valid, preview: null })).toBe(false);
  });

  it("never enables a zero-eligible or over-limit batch", () => {
    const zeroPreview = parseMobiMedicalLeadArchivePreview({
      ...preview,
      eligibleLeadCount: 0,
    });
    const tooLargePreview = parseMobiMedicalLeadArchivePreview({
      ...preview,
      eligibleLeadCount: 10_001,
    });
    const confirmation = {
      typedLeadCount: "0",
      typedFingerprint: fingerprint,
      reason: "Reset controlado de teste",
      acknowledged: true,
    };
    expect(isMobiMedicalArchiveConfirmationReady({ ...confirmation, preview: zeroPreview })).toBe(
      false,
    );
    expect(
      isMobiMedicalArchiveConfirmationReady({
        ...confirmation,
        preview: tooLargePreview,
        typedLeadCount: "10001",
      }),
    ).toBe(false);
  });

  it("accepts only receipts proving protected domains were untouched", () => {
    const receipt = {
      commandId: "008f1c5a-7908-4b4f-a645-c1c3669a5a4e",
      company: "MobiMedical",
      archivedLeadCount: 7,
      fingerprintSha256: fingerprint,
      reversible: true,
      clinicalRecordsChanged: false,
      financialRecordsChanged: false,
      identityAndAuthChanged: false,
      contactPreferencesAndSuppressionsChanged: false,
      auditAndHistoryDeleted: false,
      externalEffects: false,
      replayed: false,
    };
    expect(parseMobiMedicalLeadArchiveReceipt(receipt)?.archivedLeadCount).toBe(7);
    expect(
      parseMobiMedicalLeadArchiveReceipt({ ...receipt, financialRecordsChanged: true }),
    ).toBeNull();
  });

  it("maps known failures without exposing raw provider/database messages", () => {
    expect(safeMobiMedicalArchiveError({ message: "crm_lead_archive_snapshot_changed" })).toContain(
      "base mudou",
    );
    expect(safeMobiMedicalArchiveError({ message: "secret-token must not surface" })).not.toContain(
      "secret-token",
    );
  });
});
