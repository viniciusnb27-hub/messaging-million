import { describe, expect, it } from "vitest";
import { MOBIMEDICAL_VOICE_RESPONSE_LIBRARY } from "@/lib/eva/voice-response-library";

describe("MobiMedical reusable voice response library", () => {
  it("describes the current family capacity without promising a third dependent", () => {
    const family = MOBIMEDICAL_VOICE_RESPONSE_LIBRARY.find(
      (item) => item.intentCode === "family_dual_plans",
    );
    expect(family?.answer).toContain("titular e até dois dependentes");
    expect(family?.answer).not.toMatch(/quatro pessoas|três dependentes/i);
  });
  it("contains exactly ten canonical, non-personalized answers", () => {
    expect(MOBIMEDICAL_VOICE_RESPONSE_LIBRARY).toHaveLength(10);
    expect(new Set(MOBIMEDICAL_VOICE_RESPONSE_LIBRARY.map((item) => item.intentCode)).size).toBe(
      10,
    );
    for (const item of MOBIMEDICAL_VOICE_RESPONSE_LIBRARY) {
      expect(item.question).toMatch(/\?$/);
      expect(item.answer.length).toBeLessThanOrEqual(240);
      expect(item.answer).not.toMatch(/\b(cpf|telefone|e-mail|email)\b/i);
    }
  });
});
