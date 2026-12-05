import { describe, expect, test } from "vitest";
import {
  SALES_AGENT_CATALOG,
  SALES_AGENT_IDS,
  assertToolAllowed,
  canRetryReceipt,
  routeSalesIntent,
  transitionSalesState,
  validateSalesAutonomyCatalog,
} from "../../src/lib/orchestrator/sales-autonomy";
import { classifyOrchestratorInput } from "../../src/lib/orchestrator/classifier";

const enabled = [...SALES_AGENT_IDS];

describe("sales autonomy PR156", () => {
  test("catalog is complete and unique", () =>
    expect(() => validateSalesAutonomyCatalog()).not.toThrow());
  test("explicit human request routes to compliance", () =>
    expect(
      routeSalesIntent({
        intent: "human",
        customerKind: "b2c",
        inboundOrigin: "inbound",
        currentAgentId: "eva_sales_b2c",
        enabledAgents: enabled,
      }),
    ).toBe("eva_compliance_handoff"));
  test("existing patient routes to access", () =>
    expect(
      routeSalesIntent({
        intent: "access",
        customerKind: "existing_patient",
        inboundOrigin: "inbound",
        currentAgentId: null,
        enabledAgents: enabled,
      }),
    ).toBe("eva_access_scheduling"));
  test("an existing patient asking for a doctor is routed to secure access, including audio transcript", () => {
    for (const message of [
      "Já sou paciente e quero falar com o médico",
      "áudio transcrito: já tenho cadastro, preciso de atendimento médico",
      "quero videochamada com o doutor, já sou paciente",
    ]) {
      const classification = classifyOrchestratorInput({
        message,
        conversation: { id: "conversation-1", segment: null },
        metadata: {},
      });
      expect(classification.intent).toBe("access");
      expect(classification.segment).toBe("existing_patient");
      expect(
        routeSalesIntent({
          intent: "access",
          customerKind: "existing_patient",
          inboundOrigin: "inbound",
          currentAgentId: null,
          enabledAgents: enabled,
        }),
      ).toBe("eva_access_scheduling");
    }
  });
  test("B2B discount stays with B2B before approval guard", () =>
    expect(
      routeSalesIntent({
        intent: "discount",
        customerKind: "b2b",
        inboundOrigin: "inbound",
        currentAgentId: "eva_sales_b2b",
        enabledAgents: enabled,
      }),
    ).toBe("eva_sales_b2b"));
  test("outbound first reply routes to acquisition", () =>
    expect(
      routeSalesIntent({
        intent: "outbound_reply",
        customerKind: "unknown",
        inboundOrigin: "outbound",
        currentAgentId: null,
        enabledAgents: enabled,
      }),
    ).toBe("eva_outbound_acquisition"));
  test("auditor is never customer-facing and has no effect tools", () => {
    const auditor = SALES_AGENT_CATALOG.find((a) => a.id === "eva_sales_auditor_shadow");
    expect(auditor?.customerFacing).toBe(false);
    expect(auditor?.allowedTools).toEqual([
      "policy.evaluate",
      "audit.sales.grade",
      "audit.trace.write",
    ]);
  });
  test("tool allowlist denies B2C direct appointment", () =>
    expect(() => assertToolAllowed("eva_sales_b2c", "clinic.appointment.create")).toThrow(
      "sales_tool_denied",
    ));
  test("valid sales transition is accepted", () =>
    expect(transitionSalesState("OFFERED", "ACCEPTED")).toBe("ACCEPTED"));
  test("payment cannot skip receipt states", () =>
    expect(() => transitionSalesState("OFFERED", "PAID")).toThrow("invalid_sales_transition"));
  test("unknown effect is never blindly retried", () =>
    expect(
      canRetryReceipt({
        toolId: "sales.checkout.create",
        outcome: "unknown",
        receiptRef: null,
        occurredAt: new Date(0).toISOString(),
        retryable: true,
        reasonCode: "EFFECT_UNKNOWN",
      }),
    ).toBe(false));
});
