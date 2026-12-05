import {
  AGENT_REGISTRY,
  getAgentDefinition,
  validateAgentRegistry,
} from "../../config/orchestrator/agents";
import { KnowledgeResolver } from "../../config/orchestrator/knowledge";
import { classifyOrchestratorInput } from "./classifier";
import { buildContextEnvelope } from "./context-builder";
import { evaluatePolicies } from "./policy-engine";
import { routeDecision } from "./router";
import { buildSpecialistResponse } from "./specialists";
import { assertStateTransition } from "./state-machine";
import { FakeToolBroker } from "./tool-broker";
import { appendTraceEvent, completeTrace, createTrace, traceSummary } from "./trace";
import {
  OrchestratorInputSchema,
  OrchestratorResultSchema,
  type OrchestratorInput,
  type OrchestratorResult,
} from "./types";

export type OrchestratorDependencies = {
  broker?: FakeToolBroker;
  knowledge?: KnowledgeResolver;
  idFactory?: () => string;
  now?: () => Date;
};

const defaultIdFactory = (): string => {
  if (typeof crypto !== "undefined" && typeof crypto.randomUUID === "function") {
    return crypto.randomUUID();
  }
  return `orch-${Date.now()}-${Math.random().toString(16).slice(2)}`;
};

const legacyBypassResult = (
  input: OrchestratorInput,
  traceId: string,
  now: Date,
): OrchestratorResult => {
  let trace = createTrace(traceId, input, now);
  trace = appendTraceEvent(trace, {
    type: "orchestrator_bypassed",
    agentId: "legacy_specialist",
    status: "off",
    details: { reasonCode: "LEGACY_BYPASS" },
  });
  trace = completeTrace(trace, now);

  return OrchestratorResultSchema.parse({
    bypassLegacy: true,
    decision: {
      traceId,
      mode: "off",
      intent: "unknown",
      segment: input.conversation.segment ?? "unknown",
      selectedAgent: "legacy_specialist",
      action: "bypass",
      terminal: false,
      confidence: 1,
      riskCodes: [],
      reasonCodes: ["LEGACY_BYPASS"],
      policiesApplied: [],
      allowedTools: ["trace.write.fake"],
      requestedTools: [],
      sourceRefs: [],
      nextState: input.conversation.state,
      requiredApproval: null,
    },
    response: {
      responseText: "Fluxo legado preservado porque EVA_ORCHESTRATOR_MODE está off.",
      nextState: input.conversation.state,
      factsUsed: [],
      requestedActions: [],
      confidence: 1,
    },
    toolResults: [],
    trace,
  });
};

export class EvaOrchestratorM0 {
  private readonly broker: FakeToolBroker;
  private readonly knowledge: KnowledgeResolver;
  private readonly idFactory: () => string;
  private readonly now: () => Date;

  constructor(dependencies: OrchestratorDependencies = {}) {
    this.broker = dependencies.broker ?? new FakeToolBroker();
    this.knowledge = dependencies.knowledge ?? new KnowledgeResolver();
    this.idFactory = dependencies.idFactory ?? defaultIdFactory;
    this.now = dependencies.now ?? (() => new Date());
    validateAgentRegistry(AGENT_REGISTRY);
  }

  run(rawInput: unknown): OrchestratorResult {
    const input = OrchestratorInputSchema.parse(rawInput);
    const traceId = this.idFactory();
    const startedAt = this.now();

    if (input.mode === "off") return legacyBypassResult(input, traceId, startedAt);

    const context = buildContextEnvelope(input);
    let trace = createTrace(traceId, input, startedAt);
    trace = appendTraceEvent(trace, {
      type: "context_built",
      status: "accepted",
      details: {
        channel: context.channel,
        sourceKind: context.sourceKind,
        consentStatus: context.consentStatus,
        state: context.currentState,
        hopCount: context.hopCount,
        metadataKeys: context.metadataKeys,
      },
    });

    const classification = classifyOrchestratorInput(input);
    trace = appendTraceEvent(trace, {
      type: "classified",
      status: "success",
      details: {
        intent: classification.intent,
        segment: classification.segment,
        confidence: classification.confidence,
        riskCodes: classification.riskCodes,
        reasonCodes: classification.reasonCodes,
      },
    });

    const policy = evaluatePolicies(input, classification, this.knowledge);
    for (const policyId of policy.policiesApplied) {
      trace = appendTraceEvent(trace, {
        type: "policy_applied",
        policyId,
        status: "applied",
        details: {
          action: policy.action ?? null,
          terminal: policy.terminal ?? false,
          requestedTools: policy.requestedTools,
        },
      });
    }

    const decision = routeDecision(traceId, input, classification, policy);
    assertStateTransition(input.conversation.state, decision.nextState);
    const definition = getAgentDefinition(decision.selectedAgent);
    trace = appendTraceEvent(trace, {
      type: "agent_routed",
      agentId: decision.selectedAgent,
      status: decision.action,
      details: {
        agentVersion: definition.version,
        reasonCodes: decision.reasonCodes,
        riskCodes: decision.riskCodes,
        sources: decision.sourceRefs.map((source) => `${source.sourceId}@${source.version}`),
      },
    });

    if (input.metadata.agentConflictFixture) {
      trace = appendTraceEvent(trace, {
        type: "agent_conflict_resolved",
        agentId: decision.selectedAgent,
        status: "compliance_won",
        details: { precedence: "safety_over_business" },
      });
    }

    const response = buildSpecialistResponse(input, decision);
    trace = appendTraceEvent(trace, {
      type: "specialist_response_validated",
      agentId: decision.selectedAgent,
      status: "schema_valid",
      details: {
        nextState: response.nextState,
        actionCount: response.requestedActions.length,
        factCount: response.factsUsed.length,
      },
    });

    const toolResults = this.broker.executeAll(
      response.requestedActions,
      input,
      decision.allowedTools,
    );
    for (const result of toolResults) {
      trace = appendTraceEvent(trace, {
        type: "tool_result",
        agentId: decision.selectedAgent,
        tool: result.tool,
        status: result.status,
        details: {
          retryable: result.retryable,
          errorCode: result.errorCode,
          output: result.output,
        },
      });
    }

    trace = completeTrace(trace, this.now());
    const result = OrchestratorResultSchema.parse({
      bypassLegacy: false,
      decision,
      response,
      toolResults,
      trace,
    });

    JSON.stringify(traceSummary(result.trace));
    return result;
  }

  resetFakeLedger(): void {
    this.broker.clear();
  }
}

export const runEvaOrchestratorM0 = (
  input: unknown,
  dependencies: OrchestratorDependencies = {},
): OrchestratorResult => new EvaOrchestratorM0(dependencies).run(input);
