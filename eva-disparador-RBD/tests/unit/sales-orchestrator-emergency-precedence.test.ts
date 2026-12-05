import { describe, expect, it } from "vitest";
import { evaluateSalesOrchestratorShadow } from "../../supabase/functions/_shared/sales-orchestrator-shadow";

const base = {
  mode: "shadow",
  conversationId: "synthetic-conversation",
  incomingMessageId: "synthetic-message",
  tenantId: "synthetic-tenant",
  sourceKind: "inbound",
  consentStatus: "granted",
  currentState: "NEW",
};

describe("sales shadow emergency precedence", () => {
  it("routes an isolated emergency to the emergency handoff without sales", () => {
    const result = evaluateSalesOrchestratorShadow({ ...base, message: "Estou com dor no peito" });

    expect(result.intent).toBe("emergency");
    expect(result.selectedAgent).toBe("eva_compliance_handoff");
    expect(result.salesState).toBe("HUMAN_REQUIRED");
    expect(result.reasonCodes).toContain("EMERGENCY_DETECTED");
    expect(result.shouldAffectLegacyFlow).toBe(false);
  });

  it("preserves emergency guidance when the message also asks for a human", () => {
    const result = evaluateSalesOrchestratorShadow({
      ...base,
      message: "Estou com falta de ar e quero falar com um atendente",
    });

    expect(result.intent).toBe("emergency");
    expect(result.selectedAgent).toBe("eva_compliance_handoff");
    expect(result.reasonCodes).toEqual(
      expect.arrayContaining(["EMERGENCY_DETECTED", "HUMAN_REQUESTED"]),
    );
    expect(result.shouldAffectLegacyFlow).toBe(false);
  });

  it("preserves emergency guidance and records opt-out when both occur", () => {
    const result = evaluateSalesOrchestratorShadow({
      ...base,
      message: "Estou tendo um desmaio, pare de me mandar mensagens",
    });

    expect(result.intent).toBe("emergency");
    expect(result.selectedAgent).toBe("eva_compliance_handoff");
    expect(result.salesState).toBe("HUMAN_REQUIRED");
    expect(result.reasonCodes).toEqual(
      expect.arrayContaining(["EMERGENCY_DETECTED", "OPT_OUT_REQUESTED"]),
    );
    expect(result.riskCodes).toEqual(expect.arrayContaining(["EMERGENCY", "OPT_OUT"]));
    expect(result.shouldAffectLegacyFlow).toBe(false);
  });
});
