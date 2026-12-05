import { describe, expect, it } from "vitest";
import { parseMoneyValueInput } from "@/lib/eva/v11/format";

describe("EVA V11 opportunity value BRL input", () => {
  it("parses Brazilian decimal and thousand separators", () => {
    expect(parseMoneyValueInput("1.234,56")).toBe(1234.56);
    expect(parseMoneyValueInput("R$ 12.345,67")).toBe(12345.67);
  });

  it("accepts plain decimal values used by browser inputs", () => {
    expect(parseMoneyValueInput("1234.5")).toBe(1234.5);
    expect(parseMoneyValueInput("0,00")).toBe(0);
  });

  it("treats dot-only Brazilian thousand groups as integer values", () => {
    expect(parseMoneyValueInput("1.234")).toBe(1234);
    expect(parseMoneyValueInput("12.345.678")).toBe(12345678);
  });

  it("rejects empty, negative and over-precise values", () => {
    expect(parseMoneyValueInput("")).toBeNull();
    expect(parseMoneyValueInput("-1")).toBeNull();
    expect(parseMoneyValueInput("10,999")).toBeNull();
    expect(parseMoneyValueInput("abc")).toBeNull();
  });
});
