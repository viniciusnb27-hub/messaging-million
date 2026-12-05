import { describe, expect, it } from "vitest";
import { isDemoIdentifierValid, receivablesState } from "../src/pages/PublicSecondCopyPage";
import { onboardingEmptyDependentsMessage } from "../src/pages/OnboardingPage";

describe("public demo empty and error states", () => {
  it("validates CPF/CNPJ check digits before requesting the access code", () => {
    expect(isDemoIdentifierValid("529.982.247-25")).toBe(true);
    expect(isDemoIdentifierValid("11.222.333/0001-81")).toBe(true);
    expect(isDemoIdentifierValid("123.456.789-01")).toBe(false);
    expect(isDemoIdentifierValid("123")).toBe(false);
  });

  it("distinguishes an empty receivables result from a ready result", () => {
    expect(receivablesState([])).toBe("empty");
    expect(receivablesState([{} as never])).toBe("ready");
  });

  it("keeps the onboarding empty dependent state explicit", () => {
    expect(onboardingEmptyDependentsMessage(0)).toContain("titular");
    expect(onboardingEmptyDependentsMessage(1)).toBeUndefined();
  });
});
