import { describe, expect, it } from "vitest";
import { findGlossaryEntry } from "./glossary-text";

describe("learning glossary", () => {
  it("explains the plain SPIN term without the legacy label", () => {
    expect(findGlossaryEntry("Benefício esperado")?.description).toContain("resultado positivo");
  });

  it("recognizes technical MobiMedical terms regardless of casing", () => {
    expect(findGlossaryEntry("nr-1")?.title).toBe("NR-1");
    expect(findGlossaryEntry("COMPLIANCE")?.title).toBe("Compliance");
  });
});
