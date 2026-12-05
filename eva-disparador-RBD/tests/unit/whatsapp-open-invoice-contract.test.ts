import { describe, expect, it } from "vitest";
import { KnowledgeResolver } from "../../src/config/orchestrator/knowledge";
import { classifyOrchestratorInput } from "../../src/lib/orchestrator/classifier";
import { evaluatePolicies } from "../../src/lib/orchestrator/policy-engine";
import { routeDecision } from "../../src/lib/orchestrator/router";
import { buildSpecialistResponse } from "../../src/lib/orchestrator/specialists";
import type { OrchestratorInput } from "../../src/lib/orchestrator/types";

const input = (message: string): OrchestratorInput => ({
  message,
  mode: "fake",
  tenantId: "invoice-test-tenant",
  conversationId: "invoice-test-conversation",
  channel: "whatsapp",
  source: { kind: "support" },
  consent: { status: "not_required" },
  conversation: { state: "ACTIVE", visitedAgents: [], segment: "existing_patient", hopCount: 0 },
  metadata: { phone: "+55 (41) 99999-0000" },
});

describe("WhatsApp open invoice support", () => {
  it.each(["preciso da segunda via", "tenho uma fatura em aberto", "quero pagar minha fatura"])(
    "classifies %s as read-only open invoice support",
    (message) => {
      const request = input(message);
      const classification = classifyOrchestratorInput(request);
      const policy = evaluatePolicies(request, classification, new KnowledgeResolver());
      const decision = routeDecision("invoice-trace", request, classification, policy);
      const response = buildSpecialistResponse(request, decision);

      expect(classification.intent).toBe("open_invoice");
      expect(decision.selectedAgent).toBe("eva_access_scheduling");
      expect(decision.requestedTools).toContain("finance.open_invoice.read.fake");
      expect(response.responseText).toContain("não vou criar uma nova cobrança");
      expect(response.requestedActions[0]?.input).toMatchObject({ createCharge: false });
    },
  );

  it("does not classify a generic payment link request as second copy", () => {
    const classification = classifyOrchestratorInput(input("quero conhecer o link de pagamento"));
    expect(classification.intent).toBe("checkout");
  });
});
