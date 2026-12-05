import { describe, expect, it } from "vitest";
import { calculateQuote } from "@yatta/domain";

describe("web domain smoke test", () => {
  it("imports shared pricing engine", () => {
    const quote = calculateQuote([], {
      beneficiaries: [],
      selectedComponentCodes: [],
    });
    expect(quote.grandFirstCycleCents).toBe(0n);
  });
});
