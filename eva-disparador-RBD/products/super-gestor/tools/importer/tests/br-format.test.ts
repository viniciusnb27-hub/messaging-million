import { describe, expect, it } from "vitest";
import { brDateToIso, brMoneyToCents } from "../src/br-format.js";
import { assetReceivableRowSchema, openBalanceRowSchema } from "../src/schemas.js";

describe("brazilian formats", () => {
  it("converts dd/mm/aaaa dates and keeps ISO dates", () => {
    expect(brDateToIso("31/12/2026")).toBe("2026-12-31");
    expect(brDateToIso("1/2/2026")).toBe("2026-02-01");
    expect(brDateToIso("2026-10-10")).toBe("2026-10-10");
    expect(brDateToIso("12-31-2026")).toBe("12-31-2026");
  });

  it("reads reais with comma and keeps cents without comma", () => {
    expect(brMoneyToCents("1.234,56")).toBe("123456");
    expect(brMoneyToCents("R$ 1.234,56")).toBe("123456");
    expect(brMoneyToCents("R$1.234.567,5")).toBe("123456750");
    expect(brMoneyToCents("89,90")).toBe("8990");
    expect(brMoneyToCents("0,00")).toBe("0");
    expect(brMoneyToCents("-12,34")).toBe("-1234");
    expect(brMoneyToCents("123456")).toBe("123456");
    // Ambiguous: not guessed, the schema rejects it.
    expect(brMoneyToCents("1.234")).toBe("1.234");
    expect(brMoneyToCents("1,234,56")).toBe("1,234,56");
  });

  it("accepts brazilian date and money in the import schemas", () => {
    const row = openBalanceRowSchema.parse({
      external_contract_number: "CT-1",
      invoice_number: "F-1",
      due_date: "10/11/2026",
      amount_cents: "R$ 89,90",
      status: "OPEN",
    });
    expect(row.due_date).toBe("2026-11-10");
    expect(row.amount_cents).toBe("8990");

    const receivable = assetReceivableRowSchema.parse({
      agreement_number: "VDA-1",
      sequence: "1",
      due_date: "2026-10-10",
      original_amount_cents: "250000",
      paid_amount_cents: "0",
      correction_cents: "-1,50",
      status: "OPEN",
      source_invoice_number: "",
    });
    expect(receivable.original_amount_cents).toBe("250000");
    expect(receivable.correction_cents).toBe("-150");
  });

  it("rejects ambiguous or invalid values", () => {
    const base = {
      external_contract_number: "CT-1",
      invoice_number: "F-1",
      due_date: "2026-11-10",
      amount_cents: "100",
      status: "OPEN",
    };
    expect(openBalanceRowSchema.safeParse({ ...base, amount_cents: "1.234" }).success).toBe(false);
    expect(openBalanceRowSchema.safeParse({ ...base, amount_cents: "-1,00" }).success).toBe(false);
    expect(openBalanceRowSchema.safeParse({ ...base, due_date: "31/02/2026" }).success).toBe(false);
  });
});
