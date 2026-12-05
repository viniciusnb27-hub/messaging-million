import type { ConversationState } from "./types";

const transitions: Record<ConversationState, readonly ConversationState[]> = {
  NEW: [
    "NEW",
    "IDENTIFIED",
    "SEGMENTED",
    "QUALIFYING",
    "OFFER_PRESENTED",
    "ACTION_PENDING",
    "HANDOFF_REQUESTED",
    "CLOSED",
    "SUPPRESSED",
  ],
  IDENTIFIED: [
    "IDENTIFIED",
    "SEGMENTED",
    "QUALIFYING",
    "OFFER_PRESENTED",
    "ACTION_PENDING",
    "HANDOFF_REQUESTED",
    "CLOSED",
    "SUPPRESSED",
  ],
  SEGMENTED: [
    "SEGMENTED",
    "QUALIFYING",
    "OFFER_PRESENTED",
    "ACTION_PENDING",
    "HANDOFF_REQUESTED",
    "CLOSED",
    "SUPPRESSED",
  ],
  QUALIFYING: [
    "QUALIFYING",
    "OFFER_PRESENTED",
    "ACTION_PENDING",
    "HANDOFF_REQUESTED",
    "ONBOARDING",
    "CLOSED",
    "SUPPRESSED",
  ],
  OFFER_PRESENTED: [
    "OFFER_PRESENTED",
    "QUALIFYING",
    "ACTION_PENDING",
    "HANDOFF_REQUESTED",
    "ONBOARDING",
    "CLOSED",
    "SUPPRESSED",
  ],
  ACTION_PENDING: [
    "ACTION_PENDING",
    "QUALIFYING",
    "OFFER_PRESENTED",
    "HANDOFF_REQUESTED",
    "HANDOFF_QUEUED",
    "ONBOARDING",
    "CLOSED",
    "SUPPRESSED",
  ],
  HANDOFF_REQUESTED: ["HANDOFF_REQUESTED", "HANDOFF_QUEUED", "CLOSED", "SUPPRESSED"],
  HANDOFF_QUEUED: ["HANDOFF_QUEUED", "ONBOARDING", "ACTIVE", "CLOSED", "SUPPRESSED"],
  ONBOARDING: ["ONBOARDING", "ACTIVE", "RETENTION", "CLOSED", "SUPPRESSED"],
  ACTIVE: ["ACTIVE", "RETENTION", "HANDOFF_REQUESTED", "CLOSED", "SUPPRESSED"],
  RETENTION: ["RETENTION", "ACTIVE", "HANDOFF_REQUESTED", "CLOSED", "SUPPRESSED"],
  CLOSED: ["CLOSED", "HANDOFF_REQUESTED", "SUPPRESSED"],
  SUPPRESSED: ["SUPPRESSED"],
};
export const canTransition = (from: ConversationState, to: ConversationState) =>
  transitions[from].includes(to);
export const assertStateTransition = (from: ConversationState, to: ConversationState): void => {
  if (!canTransition(from, to))
    throw new Error(`orchestrator_invalid_state_transition:${from}->${to}`);
};
export const allowedTransitions = (state: ConversationState) => transitions[state];
