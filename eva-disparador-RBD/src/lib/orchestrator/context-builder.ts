import type { AgentId, ConversationState, OrchestratorInput, Segment } from "./types";

export type ContextEnvelope = {
  tenantId: string;
  conversationId: string;
  channel: OrchestratorInput["channel"];
  sourceKind: string;
  consentStatus: OrchestratorInput["consent"]["status"];
  currentState: ConversationState;
  currentAgent: AgentId | null;
  visitedAgents: AgentId[];
  hopCount: number;
  declaredSegment: Segment | null;
  normalizedMessage: string;
  metadataKeys: string[];
};

const normalizeMessage = (message: string): string =>
  message.normalize("NFC").replace(/\s+/g, " ").trim();

export const buildContextEnvelope = (input: OrchestratorInput): ContextEnvelope => ({
  tenantId: input.tenantId,
  conversationId: input.conversationId,
  channel: input.channel,
  sourceKind: input.source.kind,
  consentStatus: input.consent.status,
  currentState: input.conversation.state,
  currentAgent: input.conversation.currentAgent ?? null,
  visitedAgents: [...input.conversation.visitedAgents],
  hopCount: input.conversation.hopCount,
  declaredSegment: input.conversation.segment ?? null,
  normalizedMessage: normalizeMessage(input.message),
  metadataKeys: Object.keys(input.metadata).sort(),
});
