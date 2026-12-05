import { describe, expect, it } from "vitest";
import { evaluateCanonicalSalesShadow } from "../../src/lib/orchestrator/sales-orchestrator";

const base = {
  tenantId: "tenant-test",
  conversationId: "conversation-test",
  message: "Quero saber o valor do plano para minha família",
  channel: "test" as const,
  sourceKind: "inbound",
  consentStatus: "granted" as const,
  state: "NEW" as const,
  inboundOrigin: "inbound" as const,
  customerKind: "b2c" as const,
};

describe("canonical sales orchestrator on PR156", () => {
  it("keeps legacy flow sovereign while routing B2C in shadow", () => {
    const output = evaluateCanonicalSalesShadow(base);
    expect(output.shouldAffectLegacyFlow).toBe(false);
    expect(output.selectedAgent).toBe("eva_sales_b2c");
    expect(output.auditorAgent).toBe("eva_sales_auditor_shadow");
    expect(output.auditorCustomerEffect).toBe(false);
  });
  it("routes explicit human requests to compliance", () => {
    const output = evaluateCanonicalSalesShadow({
      ...base,
      message: "Quero falar com uma pessoa",
      canonicalIntent: "human",
    });
    expect(output.selectedAgent).toBe("eva_compliance_handoff");
    expect(output.shouldAffectLegacyFlow).toBe(false);
  });
  it("routes consented outbound replies to acquisition", () => {
    const output = evaluateCanonicalSalesShadow({
      ...base,
      message: "Pode me explicar?",
      sourceKind: "outbound_campaign",
      inboundOrigin: "outbound",
      canonicalIntent: "outbound_reply",
      customerKind: "unknown",
    });
    expect(output.selectedAgent).toBe("eva_outbound_acquisition");
  });
});
