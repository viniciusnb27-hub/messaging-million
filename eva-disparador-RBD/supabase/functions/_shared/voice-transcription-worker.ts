/**
 * Fail-closed hand-off contract for a future private voice worker.
 *
 * This module deliberately has no fetch implementation, provider credential,
 * media URL, or raw-media field. A provider consumer may only call this after
 * it has completed the separately governed private-media and transcription
 * phases. The returned job shape is the existing `agent_message_jobs` enqueue
 * contract; it is not a second voice orchestration path.
 */

export type VoiceTranscriptWorkerInput = {
  voiceJobId: string;
  incomingMessageId: string;
  conversationId: string;
  agentId: string;
  deviceId: string | null;
  transcript: string | null;
  transcriptionStatus: "succeeded" | "failed" | "skipped";
  /** Human control always wins over AI processing. */
  humanTakeoverActive: boolean;
  /** Must remain false until a separately approved provider rollout. */
  providerNetworkAllowed: boolean;
  /** Voice understanding must not arm any external effect. */
  externalEffectsEnabled: boolean;
};

export type VoiceTranscriptWorkerResult =
  | {
      outcome: "enqueue_agent_message";
      agentMessageJob: {
        incomingMessageId: string;
        conversationId: string;
        agentId: string;
        deviceId: string | null;
      };
      content: string;
    }
  | {
      outcome: "skipped";
      reason:
        | "human_takeover_active"
        | "provider_network_not_fail_closed"
        | "external_effects_not_fail_closed"
        | "transcription_not_succeeded"
        | "missing_transcript"
        | "invalid_agent_message_reference";
    };

const MAX_TRANSCRIPT_CHARS = 20_000;

function hasReference(value: string): boolean {
  return value.trim().length > 0;
}

/**
 * Turns a completed transcript into the *existing* agent-message job input.
 * It never performs transcription, persistence, provider requests, or effects.
 */
export function prepareVoiceTranscriptAgentMessage(
  input: VoiceTranscriptWorkerInput,
): VoiceTranscriptWorkerResult {
  if (input.humanTakeoverActive) return { outcome: "skipped", reason: "human_takeover_active" };

  // This skeleton is intentionally inert even if a caller accidentally passes
  // a true provider permission. Provider networking belongs to a later,
  // separately reviewed worker implementation.
  if (input.providerNetworkAllowed)
    return { outcome: "skipped", reason: "provider_network_not_fail_closed" };
  if (input.externalEffectsEnabled)
    return { outcome: "skipped", reason: "external_effects_not_fail_closed" };
  if (input.transcriptionStatus !== "succeeded")
    return { outcome: "skipped", reason: "transcription_not_succeeded" };

  const transcript = input.transcript?.trim() ?? "";
  if (!transcript || transcript.length > MAX_TRANSCRIPT_CHARS)
    return { outcome: "skipped", reason: "missing_transcript" };
  if (
    !hasReference(input.incomingMessageId) ||
    !hasReference(input.conversationId) ||
    !hasReference(input.agentId)
  ) {
    return { outcome: "skipped", reason: "invalid_agent_message_reference" };
  }

  return {
    outcome: "enqueue_agent_message",
    agentMessageJob: {
      incomingMessageId: input.incomingMessageId,
      conversationId: input.conversationId,
      agentId: input.agentId,
      deviceId: input.deviceId,
    },
    // The caller persists this against the existing inbound message before it
    // uses enqueue_agent_message_job; process-message-worker remains the only
    // agent/orchestration authority.
    content: `[Áudio transcrito]\n${transcript}`,
  };
}
