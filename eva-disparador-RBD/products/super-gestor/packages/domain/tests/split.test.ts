import { describe, expect, it } from "vitest";
import { calculateSplit } from "../src/split.js";

describe("split engine", () => {
  it("fecha exatamente o valor da cobrança", () => {
    const result = calculateSplit("TELEMEDICINE", 3_990n, {
      id: "rule",
      version: 1,
      items: [
        {
          recipientCode: "MOBIMEDICAL",
          productCode: "TELEMEDICINE",
          mode: "PERCENTAGE",
          basisPoints: 7500,
          priority: 1,
          receivesRemainder: false,
        },
        {
          recipientCode: "LUTO_CRUZEIRO",
          productCode: "TELEMEDICINE",
          mode: "PERCENTAGE",
          basisPoints: 2500,
          priority: 2,
          receivesRemainder: true,
        },
      ],
    });

    expect(result.reduce((sum, item) => sum + item.amountCents, 0n)).toBe(3_990n);
  });
});
