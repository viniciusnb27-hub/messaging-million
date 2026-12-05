import { EvaOrchestratorM0, type OrchestratorDependencies } from "./engine";
import type { AgentId, ConversationState, OrchestratorResult, Segment } from "./types";

export type RuntimeConversationSnapshot = {
  tenantId: string;
  conversationId: string;
  message: string;
  channel: "whatsapp" | "web" | "email" | "internal" | "test";
  sourceKind: string;
  consentStatus: "granted" | "missing" | "revoked" | "not_required";
  state: ConversationState;
  currentAgent?: AgentId;
  visitedAgents?: AgentId[];
  hopCount?: number;
  segment?: Segment;
  metadata?: Record<string, unknown>;
};

export type ShadowHookOutput = {
  shouldAffectLegacyFlow: false;
  traceId: string;
  selectedAgent: AgentId;
  intent: string;
  segment: Segment;
  action: string;
  reasonCodes: string[];
  riskCodes: string[];
  policiesApplied: string[];
  requestedTools: string[];
  responsePreview: string;
  trace: OrchestratorResult["trace"];
};

export const evaluateRuntimeMessageInShadow = (
  snapshot: RuntimeConversationSnapshot,
  dependencies: OrchestratorDependencies = {},
): ShadowHookOutput => {
  const result = new EvaOrchestratorM0(dependencies).run({
    message: snapshot.message,
    mode: "shadow",
    tenantId: snapshot.tenantId,
    conversationId: snapshot.conversationId,
    channel: snapshot.channel,
    source: { kind: snapshot.sourceKind },
    consent: { status: snapshot.consentStatus },
    conversation: {
      state: snapshot.state,
      currentAgent: snapshot.currentAgent,
      visitedAgents: snapshot.visitedAgents ?? [],
      hopCount: snapshot.hopCount ?? 0,
      segment: snapshot.segment,
    },
    metadata: snapshot.metadata ?? {},
  });
  return {
    shouldAffectLegacyFlow: false,
    traceId: result.decision.traceId,
    selectedAgent: result.decision.selectedAgent,
    intent: result.decision.intent,
    segment: result.decision.segment,
    action: result.decision.action,
    reasonCodes: result.decision.reasonCodes,
    riskCodes: result.decision.riskCodes,
    policiesApplied: result.decision.policiesApplied,
    requestedTools: result.decision.requestedTools,
    responsePreview: result.response.responseText,
    trace: result.trace,
  };
};
