import { getAgentDefinition } from "../../config/orchestrator/agents";
import type {
  AgentId,
  Classification,
  ConversationState,
  OrchestrationAction,
  OrchestrationDecision,
  OrchestratorInput,
  PolicyEvaluation,
  ReasonCode,
  RiskCode,
  ToolName,
} from "./types";

const defaultAgentFor = (c: Classification): AgentId => {
  switch (c.intent) {
    case "psychology":
    case "nutrition":
    case "plan":
    case "price":
    case "medical_care":
    case "trial":
    case "checkout":
    case "metric_query":
      return "eva_b2c_sales";
    case "b2b":
    case "institutional":
    case "partner":
    case "nr1":
    case "campaign_analysis":
      return "eva_b2b_sales";
    case "access":
    case "scheduling":
    case "standalone_consultation":
    case "open_invoice":
      return "eva_access_scheduling";
    case "human":
    case "opt_out":
    case "emergency":
    case "discount":
    case "seller_onboarding":
    case "campaign_execution":
    case "sensitive_marketing":
    case "clinical_detail":
      return "eva_compliance_handoff";
    default:
      return "eva_reception_router";
  }
};
const defaultActionFor = (c: Classification): OrchestrationAction =>
  c.intent === "unknown"
    ? "clarify"
    : c.segment === "enterprise" || c.intent === "institutional"
      ? "handoff"
      : "respond";
const defaultNextStateFor = (action: OrchestrationAction, c: Classification): ConversationState => {
  if (c.intent === "opt_out") return "SUPPRESSED";
  if (action === "handoff" || c.intent === "emergency") return "HANDOFF_REQUESTED";
  if (action === "block") return "ACTION_PENDING";
  if (action === "clarify") return "IDENTIFIED";
  if (["plan", "price", "psychology", "nutrition"].includes(c.intent)) return "OFFER_PRESENTED";
  return "QUALIFYING";
};
const unique = <T>(items: readonly T[]): T[] => [...new Set(items)];
export const routeDecision = (
  traceId: string,
  input: OrchestratorInput,
  classification: Classification,
  policy: PolicyEvaluation,
): OrchestrationDecision => {
  let selectedAgent = policy.agent ?? defaultAgentFor(classification);
  let action = policy.action ?? defaultActionFor(classification);
  let terminal = policy.terminal ?? false;
  let nextState = policy.nextState ?? defaultNextStateFor(action, classification);
  const riskCodes: RiskCode[] = unique([...classification.riskCodes, ...policy.riskCodes]);
  const reasonCodes: ReasonCode[] = unique([...classification.reasonCodes, ...policy.reasonCodes]);
  const policiesApplied = unique(policy.policiesApplied);
  const visited = input.conversation.visitedAgents;
  if (visited.includes(selectedAgent) && input.conversation.currentAgent !== selectedAgent) {
    selectedAgent = "eva_compliance_handoff";
    action = "block";
    terminal = true;
    nextState = "HANDOFF_REQUESTED";
    riskCodes.push("LOOP");
    reasonCodes.push("LOOP_PREVENTED");
    policiesApplied.push("POL-140-LOOP-PREVENTION");
  }
  if (input.conversation.hopCount >= 3) {
    selectedAgent = "eva_compliance_handoff";
    action = "block";
    terminal = true;
    nextState = "HANDOFF_REQUESTED";
    riskCodes.push("HOP_LIMIT");
    reasonCodes.push("HOP_LIMIT_REACHED");
    policiesApplied.push("POL-140-LOOP-PREVENTION");
  }
  const definition = getAgentDefinition(selectedAgent);
  if (!definition.allowedIntents.includes(classification.intent)) {
    selectedAgent = definition.fallbackAgent ?? "legacy_specialist";
    reasonCodes.push("LEGACY_BYPASS");
  }
  const resolvedDefinition = getAgentDefinition(selectedAgent);
  const allowedTools = unique(resolvedDefinition.allowedTools);
  const requestedTools: ToolName[] = [];
  for (const tool of unique(policy.requestedTools)) {
    if (allowedTools.includes(tool)) requestedTools.push(tool);
    else {
      riskCodes.push("TOOL_PERMISSION");
      reasonCodes.push("TOOL_ALLOWLIST_APPLIED");
      policiesApplied.push("POL-110-TOOL-ALLOWLIST");
      action = "block";
      terminal = true;
      nextState = "ACTION_PENDING";
    }
  }
  return {
    traceId,
    mode: input.mode,
    intent: classification.intent,
    segment: classification.segment,
    selectedAgent,
    action,
    terminal,
    confidence: classification.confidence,
    riskCodes: unique(riskCodes),
    reasonCodes: unique(reasonCodes),
    policiesApplied: unique(policiesApplied),
    allowedTools,
    requestedTools,
    sourceRefs: unique(policy.sourceRefs.map((ref) => JSON.stringify(ref))).map((s) =>
      JSON.parse(s),
    ),
    nextState,
    requiredApproval: policy.requiredApproval ?? null,
  };
};
