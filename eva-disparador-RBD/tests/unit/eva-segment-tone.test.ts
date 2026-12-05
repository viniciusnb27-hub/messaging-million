import { describe, expect, it } from "vitest";
import { resolveEvaSegmentTone } from "../../supabase/functions/_shared/eva-segment-tone";

describe("resolveEvaSegmentTone", () => {
  it.each(["mei", "MEI personal", "mei_team"])(
    "uses the light style for lead segment %s",
    (segment) => {
      const tone = resolveEvaSegmentTone(segment);

      expect(tone.audience).toBe("mei");
      expect(tone.style).toBe("light");
      expect(tone.instruction).toContain("com moderação");
      expect(tone.instruction).toContain("nunca em reclamação");
    },
  );

  it.each(["pf", "pessoa física", "b2c"])(
    "uses the light style for individual lead segment %s",
    (segment) => {
      const tone = resolveEvaSegmentTone(segment);

      expect(tone.audience).toBe("individual");
      expect(tone.style).toBe("light");
    },
  );

  it.each(["b2b", "empresa", "enterprise", "small_business"])(
    "uses the serious style for business lead segment %s",
    (segment) => {
      const tone = resolveEvaSegmentTone(segment);

      expect(tone.audience).toBe("b2b");
      expect(tone.style).toBe("serious");
      expect(tone.instruction).toContain("Não use humor");
    },
  );

  it.each(["saúde", "healthcare", "saude_b2b"])(
    "uses the serious style for health lead segment %s",
    (segment) => {
      const tone = resolveEvaSegmentTone(segment);

      expect(tone.audience).toBe("health");
      expect(tone.style).toBe("serious");
      expect(tone.instruction).toContain("Não use humor");
    },
  );

  it("does not guess a light tone when segment is missing or unknown", () => {
    expect(resolveEvaSegmentTone(null).style).toBe("serious");
    expect(resolveEvaSegmentTone("unmapped").audience).toBe("unknown");
    expect(resolveEvaSegmentTone("existing_patient").audience).toBe("unknown");
  });
});
