import { planIntegration360, type Integration360Request } from "../integrations/integration360";
import { validateUnifiedEvidence, type UnifiedEvidence } from "../evidence";
import { explainFromEden, type EdenExplainRequest } from "../eden-explain";
import { object360Readiness, type Object360Snapshot } from "../object360";

export type UnifiedRuntimeInput = {
  object360: Object360Snapshot;
  edenExplain: {
    request: EdenExplainRequest;
    answer?: string;
    ruleIds?: readonly string[];
    evidence?: readonly string[];
  };
  integration: Integration360Request;
  evidence: UnifiedEvidence;
};

export type UnifiedRuntimeDecision = {
  ready: boolean;
  reasons: readonly string[];
  object360Ready: boolean;
  edenExplainReady: boolean;
  integration: ReturnType<typeof planIntegration360>;
  evidence: ReturnType<typeof validateUnifiedEvidence>;
};

export function evaluateUnifiedRuntime(input: UnifiedRuntimeInput): UnifiedRuntimeDecision {
  const object360Ready = object360Readiness(input.object360) === "READY";
  const eden = explainFromEden(input.edenExplain.request, input.edenExplain);
  const integration = planIntegration360(input.integration);
  const evidence = validateUnifiedEvidence(input.evidence);
  const reasons = [
    ...(object360Ready ? [] : ["object360_not_ready"]),
    ...(eden.readiness === "READY" ? [] : eden.gaps),
    ...(integration.accepted ? [] : [integration.reason]),
    ...(evidence.valid ? [] : [evidence.reason]),
  ];
  return {
    ready: reasons.length === 0,
    reasons,
    object360Ready,
    edenExplainReady: eden.readiness === "READY",
    integration,
    evidence,
  };
}
