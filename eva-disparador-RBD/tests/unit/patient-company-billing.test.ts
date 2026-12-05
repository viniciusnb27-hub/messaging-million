import { describe, expect, it } from "vitest";
import {
  normalizePatientCompanyBilling,
  patientCompanyBillingText,
} from "@/lib/patient-company-billing";

describe("estado do faturado da empresa no portal", () => {
  it("mostra os limites só quando aprovado", () => {
    const billing = normalizePatientCompanyBilling({
      status: "APPROVED",
      maxLives: 20,
      dueBusinessDay: 10,
      validFrom: "2026-10-22",
      validUntil: "2027-10-22",
    });
    expect(patientCompanyBillingText(billing)).toBe(
      "Faturado autorizado, até 20 vidas, vencimento no 10º dia útil, válido até 22/10/2027.",
    );
    expect(
      normalizePatientCompanyBilling({
        status: "REQUESTED",
        maxLives: 20,
        validUntil: "2027-10-22",
      }),
    ).toEqual({
      status: "REQUESTED",
      maxLives: null,
      dueBusinessDay: null,
      validFrom: null,
      validUntil: null,
    });
  });

  it("sem aprovação, a cobrança é pré-paga", () => {
    expect(patientCompanyBillingText(null)).toContain("pré-pago");
    expect(patientCompanyBillingText(normalizePatientCompanyBilling({ status: "NONE" }))).toContain(
      "pré-pago",
    );
    expect(
      patientCompanyBillingText(normalizePatientCompanyBilling({ status: "REQUESTED" })),
    ).toContain("em análise");
    expect(
      patientCompanyBillingText(normalizePatientCompanyBilling({ status: "REJECTED" })),
    ).toContain("não autorizado");
    expect(
      patientCompanyBillingText(normalizePatientCompanyBilling({ status: "EXPIRED" })),
    ).toContain("encerrada");
  });

  it("descarta status desconhecido ou dados malformados", () => {
    expect(normalizePatientCompanyBilling({ status: "APPROVED_BY_BROWSER" })).toBeNull();
    expect(normalizePatientCompanyBilling("APPROVED")).toBeNull();
    expect(
      normalizePatientCompanyBilling({ status: "APPROVED", maxLives: -1, validUntil: "amanhã" }),
    ).toMatchObject({ maxLives: null, validUntil: null });
  });
});
