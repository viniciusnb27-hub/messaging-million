import { describe, expect, it } from "vitest";
import { cpfDigits, formatCpf } from "@/lib/patient-document-format";

describe("patient CPF display formatting", () => {
  it("formats partial and complete values without changing their digits", () => {
    expect(formatCpf("123")).toBe("123");
    expect(formatCpf("1234")).toBe("123.4");
    expect(formatCpf("1234567")).toBe("123.456.7");
    expect(formatCpf("12345678900")).toBe("123.456.789-00");
    expect(cpfDigits("123.456.789-00")).toBe("12345678900");
  });
});
