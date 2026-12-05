import { describe, expect, it } from "vitest";
import { getAiErrorMessage, isTechnicalAiFailure } from "./client-error";

describe("AI client errors", () => {
  it("does not expose provider diagnostics in the interface", () => {
    expect(isTechnicalAiFailure("AI_APICallError: Invalid API key")).toBe(true);
    expect(getAiErrorMessage(503, "Configure OPENAI_API_KEY para usar simulacoes.")).not.toMatch(/OPENAI_API_KEY/);
  });

  it("keeps clear domain errors when they are already safe", () => {
    expect(getAiErrorMessage(400, "Finalize uma conversa antes de avaliar.")).toBe("Finalize uma conversa antes de avaliar.");
  });

  it("does not render validation payloads as chat content", () => {
    const validationPayload = '{"error":{"fieldErrors":{"sessionId":["Invalid input"]}}}';

    expect(isTechnicalAiFailure(validationPayload)).toBe(true);
    expect(getAiErrorMessage(400, validationPayload)).not.toContain("fieldErrors");
  });
});
