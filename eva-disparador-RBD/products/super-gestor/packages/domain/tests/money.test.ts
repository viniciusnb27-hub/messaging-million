import { describe, expect, it } from "vitest";
import { allocateEvenly, formatBRL, percentageOf } from "../src/money.js";

describe("money", () => {
  it("calcula percentual em basis points sem ponto flutuante", () => {
    expect(percentageOf(300_000n, 100)).toBe(3_000n);
  });

  it("distribui o resto de forma determinística", () => {
    expect(allocateEvenly(100n, 3)).toEqual([34n, 33n, 33n]);
  });

  it("formata BRL", () => {
    expect(formatBRL(123_456n)).toBe("R$ 1.234,56");
  });
});
