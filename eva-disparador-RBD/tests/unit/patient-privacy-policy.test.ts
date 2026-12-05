import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import {
  PATIENT_PRIVACY_POLICY,
  patientPrivacyPolicyMatchesServer,
} from "@/lib/patient-privacy-policy";
import { isEvaPatientAppPath, patientHostRequestDecision } from "@/lib/patient-host";

const MIGRATION = "supabase/migrations/20261028330000_eva_patient_legal_retention_5y.sql";

describe("patient Privacy Policy version", () => {
  it("pins the SHA-256 of the exact text the portal shows", () => {
    const digest = createHash("sha256")
      .update(PATIENT_PRIVACY_POLICY.markdown, "utf8")
      .digest("hex");
    // Changing the text requires a new version id and hash here and in the database.
    expect(digest).toBe(PATIENT_PRIVACY_POLICY.contentSha256);
  });

  it("registers the same version, date and hash in the database migration", () => {
    const sql = readFileSync(MIGRATION, "utf8");
    expect(sql).toContain(
      `values ('${PATIENT_PRIVACY_POLICY.versionId}', '${PATIENT_PRIVACY_POLICY.effectiveAt}',\n  '${PATIENT_PRIVACY_POLICY.contentSha256}');`.replace(
        /\n/g,
        sql.includes("\r\n") ? "\r\n" : "\n",
      ),
    );
  });

  it("names the controller, the processors and the sensitive-data basis", () => {
    const text = PATIENT_PRIVACY_POLICY.markdown;
    for (const expected of [
      "MobiMedical Telemedicina",
      "Grupo Yatta",
      "LSX",
      "Asaas",
      "WhatsApp",
      "Supabase",
      "art. 11",
      "Encarregado",
      "Ederson Romualdo da Costa Junior",
      "juridico@mobimedical.com.br",
      "sa-east-1",
      "UAZAPI",
      "Salvy",
      "Contabo",
    ])
      expect(text).toContain(expected);
    // The published version is final: no legal draft banner, no open field.
    expect(text).not.toMatch(/RASCUNHO|a definir|\[Confirmar/i);
    // The portal has no Clube de Benefícios, so no Proxy Media sharing is declared.
    expect(text).not.toMatch(/Proxy Media|Clube de Benef/i);
  });

  it("matches the server only for the exact version this build ships", () => {
    const { versionId, contentSha256 } = PATIENT_PRIVACY_POLICY;
    expect(patientPrivacyPolicyMatchesServer({ accepted: false, versionId, contentSha256 })).toBe(
      true,
    );
    expect(
      patientPrivacyPolicyMatchesServer({ accepted: false, versionId: "v2", contentSha256 }),
    ).toBe(false);
    expect(
      patientPrivacyPolicyMatchesServer({
        accepted: true,
        versionId,
        contentSha256: "0".repeat(64),
      }),
    ).toBe(false);
    expect(patientPrivacyPolicyMatchesServer(undefined)).toBe(false);
  });

  it("serves the public page and the accept endpoint on the patient host only", () => {
    expect(isEvaPatientAppPath("/privacidade")).toBe(true);
    expect(patientHostRequestDecision("app.mobimedical.com.br", "/privacidade")).toBe("allow");
    expect(
      patientHostRequestDecision("app.mobimedical.com.br", "/api/patient-auth/privacy/accept"),
    ).toBe("allow");
    expect(
      patientHostRequestDecision("app.mobimedical.com.br", "/api/patient-auth/privacy/other"),
    ).toBe("deny");
  });
});
