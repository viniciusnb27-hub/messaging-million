import { describe, expect, it } from "vitest";
import { prepareVoiceTranscriptAgentMessage } from "../../supabase/functions/_shared/voice-transcription-worker.ts";

const baseInput = {
  voiceJobId: "voice-job-1",
  incomingMessageId: "message-1",
  conversationId: "conversation-1",
  agentId: "agent-1",
  deviceId: "device-1",
  transcript: "Preciso agendar uma demonstração.",
  transcriptionStatus: "succeeded" as const,
  humanTakeoverActive: false,
  providerNetworkAllowed: false,
  externalEffectsEnabled: false,
};

describe("voice transcription worker hand-off", () => {
  it("hands a completed transcript to the existing agent_message contract", () => {
    expect(prepareVoiceTranscriptAgentMessage(baseInput)).toEqual({
      outcome: "enqueue_agent_message",
      agentMessageJob: {
        incomingMessageId: "message-1",
        conversationId: "conversation-1",
        agentId: "agent-1",
        deviceId: "device-1",
      },
      content: "[Áudio transcrito]\nPreciso agendar uma demonstração.",
    });
  });

  it("gives human takeover precedence over every AI path", () => {
    expect(prepareVoiceTranscriptAgentMessage({ ...baseInput, humanTakeoverActive: true })).toEqual(
      { outcome: "skipped", reason: "human_takeover_active" },
    );
  });

  it("fails closed if a provider or external-effects flag is unexpectedly armed", () => {
    expect(
      prepareVoiceTranscriptAgentMessage({ ...baseInput, providerNetworkAllowed: true }),
    ).toEqual({ outcome: "skipped", reason: "provider_network_not_fail_closed" });
    expect(
      prepareVoiceTranscriptAgentMessage({ ...baseInput, externalEffectsEnabled: true }),
    ).toEqual({ outcome: "skipped", reason: "external_effects_not_fail_closed" });
  });

  it("does not enqueue empty, failed, or oversized transcripts", () => {
    expect(
      prepareVoiceTranscriptAgentMessage({ ...baseInput, transcriptionStatus: "failed" }),
    ).toEqual({ outcome: "skipped", reason: "transcription_not_succeeded" });
    expect(prepareVoiceTranscriptAgentMessage({ ...baseInput, transcript: "  " })).toEqual({
      outcome: "skipped",
      reason: "missing_transcript",
    });
    expect(
      prepareVoiceTranscriptAgentMessage({ ...baseInput, transcript: "x".repeat(20_001) }),
    ).toEqual({ outcome: "skipped", reason: "missing_transcript" });
  });
});
