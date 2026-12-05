/**
 * Pure prompt assembly primitives for the modular Eva prompt rollout.
 *
 * This module deliberately has no database or delivery integration. The runtime
 * caller must load the lead's CRM stage, common base and approved stage block,
 * then use the returned effectivePrompt for delivery. Shadow mode always keeps
 * the legacy prompt effective. The feature flag is opt-in and defaults off.
 */

export type ModularAgentPromptInput = {
  legacyPrompt: string;
  commonBase: string;
  /** CRM stage id from the current lead, not a model-inferred stage. */
  leadStageId: string | null;
  stageBlocks: Readonly<Record<string, string>>;
  /** Explicit per-agent flag state. Omitted means disabled. */
  flagEnabled?: boolean;
  /** Configurable rollout percentage for new conversations. Defaults to 0. */
  rolloutPercent?: number;
  /** Enables comparison only; never selects the candidate for delivery. */
  shadowMode?: boolean;
  /** Stable conversation id used only for deterministic sampling. */
  conversationId?: string;
  /** Exact eligible agent id, normally the Agente IA 2 id. */
  eligibleAgentId?: string;
  agentId?: string;
};

export type ModularAgentPromptResult = {
  candidatePrompt: string | null;
  effectivePrompt: string;
  selected: boolean;
  shadowMode: boolean;
  reason:
    | "flag_off"
    | "shadow_mode"
    | "missing_stage"
    | "missing_stage_block"
    | "not_eligible_agent"
    | "missing_conversation_id"
    | "outside_rollout"
    | "selected";
};

function rolloutBucket(conversationId: string): number {
  // FNV-1a 32-bit: stable across workers and does not call Math.random().
  let hash = 0x811c9dc5;
  for (let index = 0; index < conversationId.length; index += 1) {
    hash ^= conversationId.charCodeAt(index);
    hash = Math.imul(hash, 0x01000193);
  }
  return (hash >>> 0) % 100;
}

function assemble(commonBase: string, stageBlock: string): string | null {
  const base = commonBase.trim();
  const block = stageBlock.trim();
  if (!base || !block) return null;
  return `${base}\n\n${block}`;
}

/**
 * Builds a common-base + CRM-stage candidate and chooses the safe effective prompt.
 * No prices or business terms are generated here; callers must supply authorized text.
 */
export function resolveModularAgentPrompt(
  input: ModularAgentPromptInput,
): ModularAgentPromptResult {
  const legacyPrompt = input.legacyPrompt;
  const disabled = (
    reason: ModularAgentPromptResult["reason"],
    candidatePrompt: string | null = null,
  ) => ({
    candidatePrompt,
    effectivePrompt: legacyPrompt,
    selected: false,
    shadowMode: input.shadowMode === true,
    reason,
  });

  if (!input.leadStageId) return disabled("missing_stage");
  const stageBlock = input.stageBlocks[input.leadStageId];
  if (typeof stageBlock !== "string" || !stageBlock.trim()) {
    return disabled("missing_stage_block");
  }
  const candidatePrompt = assemble(input.commonBase, stageBlock);
  if (!candidatePrompt) return disabled("missing_stage_block");
  if (input.shadowMode === true) return disabled("shadow_mode", candidatePrompt);
  if (input.flagEnabled !== true) return disabled("flag_off", candidatePrompt);
  if (!input.agentId || input.agentId !== input.eligibleAgentId) {
    return disabled("not_eligible_agent", candidatePrompt);
  }

  const rolloutPercent = input.rolloutPercent ?? 0;
  if (!Number.isInteger(rolloutPercent) || rolloutPercent < 0 || rolloutPercent > 100) {
    return disabled("outside_rollout", candidatePrompt);
  }
  if (!input.conversationId) return disabled("missing_conversation_id", candidatePrompt);
  if (rolloutBucket(input.conversationId) >= rolloutPercent) {
    return disabled("outside_rollout", candidatePrompt);
  }

  return {
    candidatePrompt,
    effectivePrompt: candidatePrompt,
    selected: true,
    shadowMode: false,
    reason: "selected",
  };
}
