import { describe, expect, it } from "vitest";
import { validateCrmReadToolResult } from "../../src/lib/llm-gateway/crm-read-tool-results";

const empresaId = "11111111-1111-4111-8111-111111111111";
const base = {
  tool: "crm_customer360_minimized",
  empresaId,
  status: "AVAILABLE",
  source: "crm_customer_360",
  freshness: "2026-08-27T12:00:00.000Z",
  data: { customerId: "22222222-2222-4222-8222-222222222222", pipelineStage: "qualified" },
  readOnly: true,
  externalEffects: false,
  piiMode: "MINIMIZE",
} as const;

describe("CRM LLM read result boundary", () => {
  it("accepts tenant-scoped minimized read data", () =>
    expect(validateCrmReadToolResult(base).data.customerId).toBe(base.data.customerId));
  it("rejects PII/free-text fields and identifiers with invalid shape", () => {
    expect(() => validateCrmReadToolResult({ ...base, data: { email: "x@yatta.test" } })).toThrow(
      "FIELD_FORBIDDEN",
    );
    expect(() => validateCrmReadToolResult({ ...base, data: { customerId: "not-an-id" } })).toThrow(
      "ID_INVALID",
    );
  });
  it("fails closed for writes/effects and unknown fields", () => {
    expect(() => validateCrmReadToolResult({ ...base, externalEffects: true })).toThrow(
      "EFFECTS_FORBIDDEN",
    );
    expect(() => validateCrmReadToolResult({ ...base, data: { notes: "hello" } })).toThrow(
      "FIELD_FORBIDDEN",
    );
  });
});
