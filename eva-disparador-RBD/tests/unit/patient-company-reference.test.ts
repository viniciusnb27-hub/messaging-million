import { describe, expect, it } from "vitest";
import {
  normalizePatientCompanyDeclaration,
  normalizePatientCompanyCnpj,
  reduceCofreCompanyReference,
} from "../../src/lib/patient-company-reference";

const validCnpj = "11222333000181";
const sample = {
  cnpj: validCnpj,
  basic: { razaoSocial: "Empresa Exemplo Ltda", nomeFantasia: "Exemplo" },
  address: { logradouro: "Rua Um, 10", municipio: "Curitiba", uf: "pr", cep: "80000-000" },
  tax: { regime: "hidden" },
  qsa: [{ name: "Sensitive Person" }],
  contacts: { phone: "11999999999", email: "secret@example.com" },
  token: "internal-token",
  internalMetadata: { sourceId: "private" },
};

describe("patient company reference preparation", () => {
  it("uses the canonical numeric and alphanumeric CNPJ validator", () => {
    expect(normalizePatientCompanyCnpj(validCnpj)).toBe(validCnpj);
    expect(normalizePatientCompanyCnpj("12.ABC.345/01DE-35")).toBe("12ABC34501DE35");
    expect(() => normalizePatientCompanyCnpj("11222333000180")).toThrow("invalid_cnpj");
    expect(() => normalizePatientCompanyCnpj("00000000000000")).toThrow("invalid_cnpj");
    expect(() => normalizePatientCompanyCnpj("1".repeat(33))).toThrow("invalid_cnpj");
  });

  it("returns only the minimized allowlist and marks it reference-only", () => {
    const result = reduceCofreCompanyReference(validCnpj, sample);
    expect(result).toEqual({
      cnpj: validCnpj,
      companyName: "Empresa Exemplo Ltda",
      tradeName: "Exemplo",
      address: "Rua Um, 10",
      municipality: "Curitiba",
      uf: "PR",
      cep: "80000000",
      source: "YATTA_COFRE_CNPJ",
      referenceOnly: true,
    });
    expect(JSON.stringify(result)).not.toMatch(
      /tax|qsa|phone|email|token|metadata|Sensitive Person/i,
    );
  });

  it("rejects a missing, invalid, or mismatched company CNPJ", () => {
    expect(() => reduceCofreCompanyReference(validCnpj, { ...sample, cnpj: undefined })).toThrow(
      "missing_company_reference_cnpj",
    );
    expect(() =>
      reduceCofreCompanyReference(validCnpj, { ...sample, cnpj: "11222333000180" }),
    ).toThrow("invalid_cnpj");
    expect(() =>
      reduceCofreCompanyReference(validCnpj, { ...sample, cnpj: "11444777000161" }),
    ).toThrow("company_reference_cnpj_mismatch");
  });

  it("rejects malformed shapes and invalid bounded fields", () => {
    expect(() => reduceCofreCompanyReference(validCnpj, null)).toThrow(
      "invalid_company_reference_shape",
    );
    expect(() => reduceCofreCompanyReference(validCnpj, { ...sample, basic: [] })).toThrow(
      "invalid_company_reference_shape",
    );
    expect(() =>
      reduceCofreCompanyReference(validCnpj, {
        ...sample,
        address: { ...sample.address, uf: "BRA" },
      }),
    ).toThrow("invalid_company_reference_shape");
    expect(() =>
      reduceCofreCompanyReference(validCnpj, {
        ...sample,
        address: { ...sample.address, cep: "abc80000-000" },
      }),
    ).toThrow("invalid_company_reference_shape");
    expect(() =>
      reduceCofreCompanyReference(validCnpj, {
        ...sample,
        basic: { ...sample.basic, razaoSocial: "x".repeat(181) },
      }),
    ).toThrow("invalid_company_reference_shape");
  });

  it("produces the same safe reference on repeated valid input", () => {
    expect(reduceCofreCompanyReference(validCnpj, sample)).toEqual(
      reduceCofreCompanyReference(validCnpj, sample),
    );
  });

  it("rejects conflicting root and basic CNPJ values", () => {
    expect(() =>
      reduceCofreCompanyReference(validCnpj, {
        ...sample,
        basic: { ...sample.basic, cnpj: "11444777000161" },
      }),
    ).toThrow("company_reference_cnpj_mismatch");
  });

  it("normalizes a strict user declaration without source or authority fields", () => {
    expect(
      normalizePatientCompanyDeclaration({
        companyName: " Empresa Declarada ",
        tradeName: null,
        address: "Rua B",
        municipality: "Curitiba",
        uf: "PR",
        cep: "80000-000",
      }),
    ).toEqual({
      companyName: "Empresa Declarada",
      tradeName: null,
      address: "Rua B",
      municipality: "Curitiba",
      uf: "PR",
      cep: "80000000",
    });
    expect(normalizePatientCompanyDeclaration({ companyName: "Empresa" })).toEqual({
      companyName: "Empresa",
      tradeName: null,
      address: null,
      municipality: null,
      uf: null,
      cep: null,
    });
  });

  it("rejects non-object declarations, unknown authority fields, malformed values, and oversized fields", () => {
    for (const input of [
      null,
      [],
      { companyName: "Empresa", source: "YATTA_COFRE_CNPJ" },
      { companyName: "Empresa", role: "owner" },
      { companyName: " X " },
      { companyName: 123 },
      { companyName: "x".repeat(181) },
      { companyName: "Empresa", uf: "pr" },
      { companyName: "Empresa", cep: "abc80000-000" },
    ]) {
      expect(() => normalizePatientCompanyDeclaration(input)).toThrow(
        "invalid_company_declaration",
      );
    }
  });
});
