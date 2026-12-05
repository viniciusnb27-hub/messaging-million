import {
  evaluateRuntimeMessageInShadow,
  type RuntimeConversationSnapshot,
  type ShadowHookOutput,
} from "./shadow-hook";
import type { OrchestratorDependencies } from "./engine";
export type M1ShadowWorkerEnvelope = {
  tenantId: string;
  conversationId: string;
  message: string;
  channel?: RuntimeConversationSnapshot["channel"];
  sourceKind?: string;
  consentStatus?: RuntimeConversationSnapshot["consentStatus"];
  state?: RuntimeConversationSnapshot["state"];
  hopCount?: number;
  metadata?: Record<string, unknown>;
};
export type M1ShadowEvidence = {
  shouldAffectLegacyFlow: false;
  traceId: string;
  selectedAgent: string;
  intent: string;
  segment: string;
  action: string;
  riskCodes: string[];
  reasonCodes: string[];
  policyCount: number;
  requestedToolCount: number;
};
export function evaluateM1ShadowWorkerEnvelope(
  envelope: M1ShadowWorkerEnvelope,
  dependencies: OrchestratorDependencies = {},
): M1ShadowEvidence {
  const output: ShadowHookOutput = evaluateRuntimeMessageInShadow(
    {
      tenantId: envelope.tenantId,
      conversationId: envelope.conversationId,
      message: envelope.message,
      channel: envelope.channel ?? "internal",
      sourceKind: envelope.sourceKind ?? "process_message_worker_shadow",
      consentStatus: envelope.consentStatus ?? "missing",
      state: envelope.state ?? "NEW",
      hopCount: envelope.hopCount ?? 0,
      metadata: envelope.metadata ?? {},
    },
    dependencies,
  );
  return {
    shouldAffectLegacyFlow: false,
    traceId: output.traceId,
    selectedAgent: output.selectedAgent,
    intent: output.intent,
    segment: output.segment,
    action: output.action,
    riskCodes: output.riskCodes,
    reasonCodes: output.reasonCodes,
    policyCount: output.policiesApplied.length,
    requestedToolCount: output.requestedTools.length,
  };
}
