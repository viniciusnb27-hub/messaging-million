import { describe, expect, it } from "vitest";
import { fallbackEvaluation } from "@/lib/ai/fallback";
import { evaluationReportSchema } from "@/lib/ai/schemas";

describe("AI schemas", () => {
  it("accepts deterministic fallback evaluation", () => {
    const report = fallbackEvaluation("Cliente: Quanto custa? Vendedor: Quantas vidas vocês têm?");
    expect(() => evaluationReportSchema.parse(report)).not.toThrow();
  });
});
