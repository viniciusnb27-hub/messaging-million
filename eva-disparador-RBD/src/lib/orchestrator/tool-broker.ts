import {
  ToolActionRequestSchema,
  ToolBrokerResultSchema,
  type OrchestratorInput,
  type ToolActionRequest,
  type ToolBrokerResult,
  type ToolName,
} from "./types";
const stableValue = (value: unknown): unknown =>
  Array.isArray(value)
    ? value.map(stableValue)
    : value && typeof value === "object"
      ? Object.fromEntries(
          Object.entries(value as Record<string, unknown>)
            .sort(([a], [b]) => a.localeCompare(b))
            .map(([k, v]) => [k, stableValue(v)]),
        )
      : value;
const fingerprint = (request: ToolActionRequest) =>
  JSON.stringify(stableValue({ tool: request.tool, input: request.input }));
const isFakeTool = (tool: ToolName) => tool.endsWith(".fake");
const unreachableTool = (tool: never): never => {
  throw new Error(`Unhandled fake tool fixture: ${tool}`);
};
const simulatedOutput = (
  request: ToolActionRequest,
  input: OrchestratorInput,
): Record<string, unknown> => {
  switch (request.tool) {
    case "knowledge.source.read.fake":
    case "knowledge.price.read.fake":
      return {
        found: Array.isArray(request.input.sourceRefs) && request.input.sourceRefs.length > 0,
        sourceRefs: request.input.sourceRefs ?? [],
      };
    case "identity.lookup.fake":
      return {
        found: Boolean(input.metadata.identityFixture || input.metadata.duplicateIdentity),
        subjectRef: input.metadata.identityFixture ? "existing_subject" : "new_subject",
      };
    case "crm.lead.upsert.fake":
      return {
        outcome: request.input.identityOutcome ?? "created",
        duplicatesCreated: 0,
        leadRef: "fake_lead",
      };
    case "crm.opportunity.create.fake":
      return {
        outcome: "created",
        opportunityRef: "fake_opportunity",
        segment: request.input.segment,
      };
    case "consent.suppress.fake":
      return { applied: true, propagated: true, scope: request.input.scope };
    case "handoff.request.fake":
      return { queued: true, handoffRef: "fake_handoff", targetQueue: request.input.targetQueue };
    case "clinic.catalog.read.fake":
      return {
        // Ferramenta falsa de teste: nomes sintéticos; a lista real vem da LSX.
        specialties: ["Especialidade simulada A", "Especialidade simulada B"],
        days: ["2026-08-17", "2026-08-18"],
        times: ["09:00", "14:00"],
      };
    case "finance.open_invoice.read.fake":
      return {
        found: false,
        invoice: null,
        reusedPaymentUrl: null,
        createdCharge: false,
        externalEffect: false,
      };
    case "clinic.appointment.create.fake":
      return { created: true, appointmentRef: "fake_appointment", externalEffect: false };
    case "sales.trial.activate.fake":
      return {
        activated: true,
        trialRef: "fake_trial",
        externalEffect: false,
        receiptStatus: "simulated",
      };
    case "sales.checkout.create.fake":
      return {
        checkoutRef: "fake_checkout",
        externalEffect: false,
        paymentStatus: "pending_reconciliation",
      };
    case "supervision.approval.request.fake":
      return { status: "pending", approval: request.input.approval };
    case "incident.create.fake":
      return { recorded: true, incidentRef: "fake_incident", riskCodes: request.input.riskCodes };
    case "trace.write.fake":
      return { recorded: true, traceId: request.input.traceId };
    default:
      return unreachableTool(request.tool);
  }
};
type LedgerEntry = { fingerprint: string; result: ToolBrokerResult };
export class FakeToolBroker {
  private readonly ledger = new Map<string, LedgerEntry>();
  execute(
    rawRequest: ToolActionRequest,
    input: OrchestratorInput,
    allowedTools: readonly ToolName[],
  ): ToolBrokerResult {
    const request = ToolActionRequestSchema.parse(rawRequest);
    if (input.mode === "shadow")
      return ToolBrokerResultSchema.parse({
        requestId: request.id,
        tool: request.tool,
        status: "skipped",
        output: { reason: "shadow_no_write_or_execution" },
        retryable: false,
        errorCode: null,
      });
    if (input.mode !== "fake")
      return ToolBrokerResultSchema.parse({
        requestId: request.id,
        tool: request.tool,
        status: "blocked",
        output: {},
        retryable: false,
        errorCode: "orchestrator_tool_mode_not_fake",
      });
    if (!isFakeTool(request.tool) || !allowedTools.includes(request.tool))
      return ToolBrokerResultSchema.parse({
        requestId: request.id,
        tool: request.tool,
        status: "blocked",
        output: {},
        retryable: false,
        errorCode: "orchestrator_tool_not_allowed",
      });
    if (request.risk !== "read" && !request.confirmed)
      return ToolBrokerResultSchema.parse({
        requestId: request.id,
        tool: request.tool,
        status: "blocked",
        output: {},
        retryable: false,
        errorCode: "orchestrator_confirmation_required",
      });
    const currentFingerprint = fingerprint(request);
    const previous = this.ledger.get(request.idempotencyKey);
    if (previous) {
      if (previous.fingerprint !== currentFingerprint)
        return ToolBrokerResultSchema.parse({
          requestId: request.id,
          tool: request.tool,
          status: "blocked",
          output: {},
          retryable: false,
          errorCode: "orchestrator_idempotency_conflict",
        });
      return ToolBrokerResultSchema.parse({
        ...previous.result,
        requestId: request.id,
        status: "replayed",
      });
    }
    if (input.metadata.toolFixture === "crm_unavailable" && request.tool.startsWith("crm."))
      return ToolBrokerResultSchema.parse({
        requestId: request.id,
        tool: request.tool,
        status: "failed",
        output: { contextPreserved: true, duplicatesCreated: 0 },
        retryable: true,
        errorCode: "fake_crm_unavailable",
      });
    const result = ToolBrokerResultSchema.parse({
      requestId: request.id,
      tool: request.tool,
      status: "simulated",
      output: simulatedOutput(request, input),
      retryable: false,
      errorCode: null,
    });
    this.ledger.set(request.idempotencyKey, { fingerprint: currentFingerprint, result });
    return result;
  }
  executeAll(
    requests: readonly ToolActionRequest[],
    input: OrchestratorInput,
    allowedTools: readonly ToolName[],
  ) {
    return requests.map((r) => this.execute(r, input, allowedTools));
  }
  clear() {
    this.ledger.clear();
  }
}
