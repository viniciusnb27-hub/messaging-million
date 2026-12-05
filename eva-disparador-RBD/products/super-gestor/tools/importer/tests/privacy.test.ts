import { describe, expect, it } from "vitest";
import {
  buildImportRecord,
  buildLocalReport,
  maskValue,
  resolveOperator,
  scrubText,
} from "../src/privacy.js";
import { counterpartyRowSchema, customerRowSchema } from "../src/schemas.js";
import { validateCsv } from "../src/validator.js";

// Dados fictícios: CPF de teste válido e contatos inventados.
const CPF = "52998224725";
const PHONE = "41987654321";
const EMAIL = "maria.ficticia@example.com";
const OPERATOR = "6f1c2a3b-4d5e-4f60-8a7b-9c0d1e2f3a4b";

const customersCsv = `external_id,full_name,cpf,email,phone,birth_date
C1,Maria Ficticia,${CPF},${EMAIL},${PHONE},1980-01-01
C2,Joao Inventado,123,joao.invalido,${PHONE},1980-13-40
C1,Ana Exemplo,,,${PHONE},`;

function sensitiveLeaks(serialized: string): string[] {
  return [
    CPF,
    PHONE,
    EMAIL,
    "Maria Ficticia",
    "Joao Inventado",
    "joao.invalido",
    "1980-01-01",
  ].filter((value) => serialized.includes(value));
}

describe("masking", () => {
  it("masks CPF, phone, e-mail and unknown columns", () => {
    expect(maskValue("cpf", CPF)).toBe("529***25");
    expect(maskValue("phone", PHONE)).toBe("419***21");
    expect(maskValue("billing_phone", "4133334444")).toBe("***4444");
    expect(maskValue("email", EMAIL)).toBe("m***@example.com");
    expect(maskValue("full_name", "Maria Ficticia")).toBe("M***");
    expect(maskValue("street", "Rua das Flores")).toBe("R***");
    expect(maskValue("birth_date", "1980-01-01")).toBe("1***");
  });

  it("keeps operational codes, enums and amounts readable", () => {
    expect(maskValue("status", "ACTIVE")).toBe("ACTIVE");
    expect(maskValue("amount_cents", "12,3x")).toBe("12,3x");
    expect(maskValue("due_date", "2026-13-01")).toBe("2026-13-01");
    expect(maskValue("external_id", "CLI-001")).toBe("CLI-001");
  });

  it("masks a code column that was filled with a CPF or e-mail", () => {
    expect(maskValue("external_id", CPF)).toBe("529***25");
    expect(maskValue("external_id", "529.982.247-25")).toBe("529***25");
    expect(maskValue("external_id", EMAIL)).toBe("m***@example.com");
  });

  it("scrubs CPF, CNPJ, phone and e-mail from free text", () => {
    const text = scrubText(`linha com ${CPF}, 11.222.333/0001-81, ${PHONE} e ${EMAIL}`);
    expect(text).not.toContain(CPF);
    expect(text).not.toContain("11.222.333/0001-81");
    expect(text).not.toContain(PHONE);
    expect(text).not.toContain(EMAIL);
  });
});

describe("local report", () => {
  it("keeps only counts and masked errors, never the rows", () => {
    const result = validateCsv(customersCsv, customerRowSchema, (row) => row.external_id);
    const report = buildLocalReport({
      result,
      tenantSlug: "luto-cruzeiro",
      importType: "customers",
      now: new Date("2026-10-17T12:00:00Z"),
    });
    const serialized = JSON.stringify(report);

    expect(report.counts).toEqual({
      totalRows: 3,
      validRows: 2,
      invalidRows: 1,
      errors: result.errors.length,
      duplicateKeys: 1,
    });
    expect(report.fileHash).toBe(result.fileHash);
    expect(report.duplicates).toEqual([{ maskedKey: "C1", rows: [2, 4] }]);
    expect(report.errors.map((error) => error.field).sort()).toEqual([
      "birth_date",
      "cpf",
      "email",
    ]);
    expect(report.errors.every((error) => error.row === 3)).toBe(true);
    expect(report.errors.find((error) => error.field === "email")?.maskedValue).toBe("j***");
    expect(serialized).not.toContain('validRows":[');
    expect(serialized).not.toContain("raw");
    expect(sensitiveLeaks(serialized)).toEqual([]);
  });

  it("does not leak the counterparty identifier when the row fails", () => {
    const csv = `external_id,party_type,display_name,identifier_type,identifier,billing_phone,billing_email,status
P1,PERSON,Maria Ficticia,CNPJ,${CPF},,,ACTIVE`;
    const result = validateCsv(csv, counterpartyRowSchema, (row) => row.external_id);
    const serialized = JSON.stringify(
      buildLocalReport({ result, tenantSlug: "celomar-patrimonio", importType: "counterparties" }),
    );
    expect(result.errors.length).toBeGreaterThan(0);
    expect(sensitiveLeaks(serialized)).toEqual([]);
  });
});

describe("apply record", () => {
  it("requires the operator profile id", () => {
    expect(() => resolveOperator({})).toThrow(/--operator/);
    expect(() => resolveOperator({ argument: "operador" })).toThrow(/UUID/);
    expect(resolveOperator({ environment: OPERATOR.toUpperCase(), osUser: "op" })).toEqual({
      profileId: OPERATOR,
      osUser: "op",
    });
  });

  it("stores only the file hash, counts and who ran it", () => {
    const csv = `external_id,full_name,cpf,email,phone
C1,Maria Ficticia,${CPF},${EMAIL},${PHONE}`;
    const result = validateCsv(csv, customerRowSchema, (row) => row.external_id);
    const record = buildImportRecord({
      result,
      organizationId: "00000000-0000-4000-8000-000000000001",
      tenantSlug: "luto-cruzeiro",
      importType: "customers",
      operator: resolveOperator({ argument: OPERATOR }),
    });

    expect(record.requested_by).toBe(OPERATOR);
    expect(record.file_hash).toBe(result.fileHash);
    expect(record.import_type).toBe("CUSTOMERS");
    expect(record.total_rows).toBe(1);
    expect(record.valid_rows).toBe(1);
    expect(record.error_rows).toBe(0);
    expect(Object.keys(record.metadata)).not.toContain("normalizedRows");
    expect(Object.keys(record.metadata)).not.toContain("sourceFile");
    expect(sensitiveLeaks(JSON.stringify(record))).toEqual([]);
  });
});
