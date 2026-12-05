import { describe, expect, it } from "vitest";
import { FakeToolBroker } from "../../src/lib/orchestrator/tool-broker";
import type { OrchestratorInput, ToolActionRequest } from "../../src/lib/orchestrator/types";

const input: OrchestratorInput = {
  message: "Preciso da segunda via da fatura.",
  mode: "fake",
  tenantId: "broker-remediation-tenant",
  conversationId: "broker-remediation-conversation",
  channel: "test",
  source: { kind: "test" },
  consent: { status: "not_required" },
  conversation: { state: "ACTIVE", visitedAgents: [], segment: "existing_patient", hopCount: 0 },
  metadata: {},
};

const openInvoiceRequest: ToolActionRequest = {
  id: "broker-remediation-request",
  tool: "finance.open_invoice.read.fake",
  risk: "read",
  input: { createCharge: false, operation: "read_open_invoice_reuse_url" },
  idempotencyKey: "broker-remediation-idempotency",
  confirmed: true,
};

describe("FakeToolBroker finance fixture", () => {
  it("simulates a read-only invoice lookup without creating a charge", () => {
    const result = new FakeToolBroker().execute(openInvoiceRequest, input, [
      openInvoiceRequest.tool,
    ]);

    expect(result).toMatchObject({
      status: "simulated",
      retryable: false,
      errorCode: null,
      output: {
        found: false,
        invoice: null,
        reusedPaymentUrl: null,
        createdCharge: false,
        externalEffect: false,
      },
    });
  });
});
