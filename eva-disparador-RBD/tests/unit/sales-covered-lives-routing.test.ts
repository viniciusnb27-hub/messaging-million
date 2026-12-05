import { describe, expect, it } from "vitest";
import {
  evaluateSalesOrchestratorShadow,
  resolveCoveredLives,
} from "../../supabase/functions/_shared/sales-orchestrator-shadow";

const base = {
  mode: "shadow",
  conversationId: "conversation-test",
  incomingMessageId: "message-test",
  tenantId: "tenant-test",
  sourceKind: "inbound",
  consentStatus: "granted",
  currentState: "NEW",
};

describe("sales covered-lives routing", () => {
  it.each([1, 2, 3, 4])("keeps %i lives in the digital B2C flow", (count) => {
    const output = evaluateSalesOrchestratorShadow({
      ...base,
      message: `Quero cobertura para ${count} vidas`,
    });
    expect(output.selectedAgent).toBe("eva_sales_b2c");
    expect(output.reasonCodes).toContain("DIGITAL_FLOW_BELOW_B2B_THRESHOLD");
    expect(output.handoff.receiptStatus).toBe("not_requested");
    expect(output.shouldAffectLegacyFlow).toBe(false);
  });

  it.each([5, 12])("requires human B2B handling and a receipt for %i lives", (count) => {
    const output = evaluateSalesOrchestratorShadow({
      ...base,
      message: `Nossa empresa precisa cobrir ${count} vidas`,
    });
    expect(output.selectedAgent).toBe("eva_sales_b2b");
    expect(output.handoff).toEqual({ required: true, receiptStatus: "receipt_required" });
    expect(output.reasonCodes).toContain("B2B_LIVES_HUMAN_HANDOFF_REQUIRED");
    expect(output.shouldAffectLegacyFlow).toBe(false);
  });

  it("requests clarification for ambiguous or conflicting counts", () => {
    expect(resolveCoveredLives("Quero plano para algumas pessoas").status).toBe("ambiguous");
    expect(resolveCoveredLives("Quero cobrir 4 vidas ou 6 vidas").status).toBe("conflict");
    const output = evaluateSalesOrchestratorShadow({
      ...base,
      message: "Quero contratar para minha empresa",
    });
    expect(output.selectedAgent).toBe("eva_orchestrator");
    expect(output.reasonCodes).toContain("LIVES_COUNT_REQUIRED_BEFORE_SALES_ACTION");
    expect(output.handoff.required).toBe(true);
  });

  it("preserves opt-out, human, emergency, and existing-patient priority over sales", () => {
    const optOut = evaluateSalesOrchestratorShadow({ ...base, message: "Pare, são 8 vidas" });
    const human = evaluateSalesOrchestratorShadow({
      ...base,
      message: "Quero falar com uma pessoa sobre 8 vidas",
    });
    const emergency = evaluateSalesOrchestratorShadow({
      ...base,
      message: "Tenho falta de ar",
    });
    const patient = evaluateSalesOrchestratorShadow({
      ...base,
      message: "Já sou paciente e preciso acessar meu portal",
    });
    expect(optOut.selectedAgent).toBe("eva_compliance_handoff");
    expect(human.intent).toBe("human");
    expect(emergency.intent).toBe("emergency");
    expect(patient.selectedAgent).toBe("eva_access_scheduling");
  });

  it("blocks neutral shadow sales routing for a persisted opt-out", () => {
    const output = evaluateSalesOrchestratorShadow({
      ...base,
      message: "Oi",
      consentStatus: "revoked",
    });
    expect(output.selectedAgent).toBe("eva_compliance_handoff");
    expect(output.reasonCodes).toContain("CONSENT_REVOKED");
    expect(output.riskCodes).toContain("OPT_OUT");
    expect(output.shouldAffectLegacyFlow).toBe(false);
  });

  it("fails closed when the persisted consent state cannot be read", () => {
    const output = evaluateSalesOrchestratorShadow({
      ...base,
      message: "Oi",
      consentStatus: "unknown",
    });
    expect(output.selectedAgent).toBe("eva_compliance_handoff");
    expect(output.reasonCodes).toContain("CONSENT_STATE_UNAVAILABLE");
    expect(output.shouldAffectLegacyFlow).toBe(false);
  });

  it("records product interest as candidates without activating either product", () => {
    const output = evaluateSalesOrchestratorShadow({
      ...base,
      message: "Mobimedical e Freemobi para 4 pessoas",
    });
    expect(output.productMentions).toEqual(["mobimedical", "freemobi"]);
    expect(output.productResolution).toBe("registry_required");
    expect(output.shouldAffectLegacyFlow).toBe(false);
  });
});
