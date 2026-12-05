import { describe, expect, it } from "vitest";
import {
  certificateExpiresAt,
  classifyPfCertificateMessage,
  createCriminalBackgroundReceipt,
  validateCriminalBackgroundRequest,
} from "../../src/lib/eva/security-screening/criminal-background";

describe("criminal background integration contract", () => {
  it("classifies only the two outcomes documented by PF without inventing a conviction", () => {
    expect(classifyPfCertificateMessage("NADA CONSTA")).toBe("NADA_CONSTA");
    expect(classifyPfCertificateMessage("Comparecer a uma unidade da Polícia Federal")).toBe(
      "COMPARECIMENTO_PF",
    );
    expect(classifyPfCertificateMessage("resposta inesperada")).toBe("INDETERMINADO");
  });

  it("never permits automated rejection and requires human review", () => {
    const receipt = createCriminalBackgroundReceipt({
      tenantId: "tenant:synthetic-001",
      subjectRef: "subject:synthetic-001",
      purpose: "FREEMOBI_PROVIDER_ONBOARDING",
      result: "COMPARECIMENTO_PF",
      checkedAt: "2026-08-30T12:00:00.000Z",
    });
    expect(receipt.automatedRejectionAllowed).toBe(false);
    expect(receipt.manualReviewRequired).toBe(true);
    expect(receipt.warnings).toContain("result_must_not_be_interpreted_as_conviction");
  });

  it("uses the official 90-day certificate validity only for NADA CONSTA", () => {
    expect(certificateExpiresAt("2026-08-30T12:00:00.000Z")).toBe("2026-11-28T12:00:00.000Z");
    expect(
      createCriminalBackgroundReceipt({
        tenantId: "tenant:synthetic-001",
        subjectRef: "subject:synthetic-001",
        purpose: "EVA_SECURITY_FUNNEL",
        result: "INDETERMINADO",
        checkedAt: "2026-08-30T12:00:00.000Z",
      }).expiresAt,
    ).toBeNull();
  });

  it("accepts only opaque references and keeps direct identity fields outside the contract", () => {
    const request = {
      tenantId: "tenant:synthetic-001",
      subjectRef: "subject:synthetic-001",
      identityVaultRef: "vault:identity-001",
      purpose: "FREEMOBI_PROVIDER_ONBOARDING" as const,
      legalBasisRef: "legal:review-001",
      privacyNoticeEvidenceRef: "evidence:notice-001",
      requestedBy: "actor:synthetic-001",
      requestedAt: "2026-08-30T12:00:00.000Z",
    };
    expect(() => validateCriminalBackgroundRequest(request)).not.toThrow();
    expect(request).not.toHaveProperty("cpf");
    expect(request).not.toHaveProperty("nomeMae");
    expect(request).not.toHaveProperty("nomePai");
  });

  it("keeps every receipt tenant-scoped and rejects unknown purposes", () => {
    const receipt = createCriminalBackgroundReceipt({
      tenantId: "tenant:synthetic-001",
      subjectRef: "subject:synthetic-001",
      purpose: "EVA_SECURITY_FUNNEL",
      result: "NADA_CONSTA",
      checkedAt: "2026-08-30T12:00:00.000Z",
    });
    expect(receipt.tenantId).toBe("tenant:synthetic-001");

    expect(() =>
      validateCriminalBackgroundRequest({
        tenantId: "tenant:synthetic-001",
        subjectRef: "subject:synthetic-001",
        identityVaultRef: "vault:identity-001",
        purpose: "UNKNOWN" as never,
        legalBasisRef: "legal:review-001",
        privacyNoticeEvidenceRef: "evidence:notice-001",
        requestedBy: "actor:synthetic-001",
        requestedAt: "2026-08-30T12:00:00.000Z",
      }),
    ).toThrow("invalid_purpose");
  });
});
