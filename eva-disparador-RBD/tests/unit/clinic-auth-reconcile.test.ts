import { describe, expect, it, vi } from "vitest";
import { normalizeCpf, validCpf, validReason } from "@/lib/eva/clinic-auth-reconcile";

describe("clinic auth reconciliation helpers", () => {
  it("normalizes and validates exact CPF input", () => {
    expect(normalizeCpf("529.982.247-25")).toBe("52998224725");
    expect(validCpf("529.982.247-25")).toBe(true);
    expect(validCpf("5299822472")).toBe(false);
  });

  it("requires a bounded human justification", () => {
    expect(validReason("motivo insuficiente")).toBe(true);
    expect(validReason("curto")).toBe(false);
    expect(validReason("x".repeat(501))).toBe(false);
  });

  it("keeps malformed input fail-closed", () => {
    expect(validCpf("not-a-cpf")).toBe(false);
    expect(validReason("raw backend error details")).toBe(true);
    vi.clearAllMocks();
  });
});
