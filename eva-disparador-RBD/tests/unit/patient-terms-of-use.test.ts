import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { PATIENT_TERMS_OF_USE, patientTermsOfUseMatchesServer } from "@/lib/patient-terms-of-use";
import { patientCancellationFineCents } from "@/lib/patient-contract-client";
import { isEvaPatientAppPath, patientHostRequestDecision } from "@/lib/patient-host";

const MIGRATION = "supabase/migrations/20261028330000_eva_patient_legal_retention_5y.sql";
const CONTRACT_TEST = "supabase/tests/database/eva_patient_contract_fidelity_terms.test.sql";
const DRAFT = "termos/TERMOS-USO-RASCUNHO.md";

describe("patient Terms of Use version", () => {
  it("pins the SHA-256 of the exact text the portal shows", () => {
    const digest = createHash("sha256").update(PATIENT_TERMS_OF_USE.markdown, "utf8").digest("hex");
    // Changing the text requires a new version id and hash here and in the database.
    expect(digest).toBe(PATIENT_TERMS_OF_USE.contentSha256);
  });

  it("registers the same version, date and hash in the database migration and its test", () => {
    const sql = readFileSync(MIGRATION, "utf8");
    expect(sql).toContain(
      `values ('${PATIENT_TERMS_OF_USE.versionId}', '${PATIENT_TERMS_OF_USE.effectiveAt}',\n  '${PATIENT_TERMS_OF_USE.contentSha256}');`.replace(
        /\n/g,
        sql.includes("\r\n") ? "\r\n" : "\n",
      ),
    );
    expect(readFileSync(CONTRACT_TEST, "utf8")).toContain(PATIENT_TERMS_OF_USE.contentSha256);
  });

  it("states the owner's commercial and contract rules", () => {
    const text = PATIENT_TERMS_OF_USE.markdown;
    for (const expected of [
      "MOBIMEDICAL LTDA",
      "67.043.320/0001-08",
      "LSX",
      "fidelidade de 12 meses",
      "multa de 30% (trinta por cento) sobre o valor do período não utilizado",
      "aceite de faturamento",
      "Asaas",
      "NR-1",
      "em breve",
      "Dependentes",
      "não envia link de pagamento",
      "art. 49",
      "até o fim do ciclo já pago",
      "5º dia útil do mês seguinte",
      "cobrada por PIX, disponível na aba Financeiro, com vencimento em 5 dias úteis",
      "uma única vez, o **aceite de faturamento**",
    ])
      expect(text).toContain(expected);
    // Approved for publication: no draft banner and no open fields.
    expect(text).not.toMatch(/RASCUNHO|\[a definir/);
  });

  it("keeps the review copy for the owner identical to the shipped text", () => {
    expect(readFileSync(DRAFT, "utf8").replace(/\r\n/g, "\n")).toContain(
      PATIENT_TERMS_OF_USE.markdown,
    );
  });

  it("computes the fine example of the text the same way as the database", () => {
    expect(PATIENT_TERMS_OF_USE.markdown).toContain("30% × R$ 39,90 × 7 = R$ 83,79");
    expect(patientCancellationFineCents(3990, 7)).toBe(8379);
    expect(patientCancellationFineCents(5990, 11)).toBe(19767);
    expect(patientCancellationFineCents(49900, 11)).toBe(164670);
    expect(patientCancellationFineCents(3990, 0)).toBe(0);
  });

  it("matches the server only for the exact version this build ships", () => {
    const { versionId, contentSha256 } = PATIENT_TERMS_OF_USE;
    expect(patientTermsOfUseMatchesServer({ accepted: false, versionId, contentSha256 })).toBe(
      true,
    );
    expect(
      patientTermsOfUseMatchesServer({ accepted: false, versionId: "v2", contentSha256 }),
    ).toBe(false);
    expect(
      patientTermsOfUseMatchesServer({ accepted: true, versionId, contentSha256: "1".repeat(64) }),
    ).toBe(false);
    expect(patientTermsOfUseMatchesServer(undefined)).toBe(false);
  });

  it("serves the public page and the contract endpoints on the patient host only", () => {
    expect(isEvaPatientAppPath("/termos")).toBe(true);
    for (const path of [
      "/termos",
      "/api/patient-auth/terms/accept",
      "/api/patient-auth/plan/cancel",
      "/api/patient-auth/billing/accept",
    ])
      expect(patientHostRequestDecision("app.mobimedical.com.br", path)).toBe("allow");
    expect(
      patientHostRequestDecision("app.mobimedical.com.br", "/api/patient-auth/plan/other"),
    ).toBe("deny");
  });
});
