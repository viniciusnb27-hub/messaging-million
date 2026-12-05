/**
 * Pure readiness contract for inbound WhatsApp voice.
 *
 * This module deliberately accepts metadata only. It has no provider,
 * transport, persistence, configuration, or dispatch dependency.
 */

export const VOICE_CHANNEL = "whatsapp" as const;
export const VOICE_INPUT = "audio" as const;
export const VOICE_OUTPUT = "text" as const;
export const VOICE_RAW_AUDIO_PERSISTENCE = "forbidden" as const;
export const VOICE_RETENTION_YEARS = 5 as const;

export const VOICE_READINESS_MODES = ["fake", "shadow", "real"] as const;
export type VoiceReadinessMode = (typeof VOICE_READINESS_MODES)[number];

export type VoiceReadinessRequest = {
  channel: string;
  input: string;
  output: string;
  mode: VoiceReadinessMode;
  hasRawAudioPersistence?: boolean;
  retentionYears?: number;
};

export type VoiceReadinessDecision = {
  accepted: boolean;
  ready: boolean;
  mode: VoiceReadinessMode;
  channel: typeof VOICE_CHANNEL;
  input: typeof VOICE_INPUT;
  output: typeof VOICE_OUTPUT;
  rawAudioPersistence: typeof VOICE_RAW_AUDIO_PERSISTENCE;
  retentionYears: typeof VOICE_RETENTION_YEARS;
  dispatch: "BLOCKED";
  effect: "NONE";
  reason:
    | "unsupported_channel"
    | "unsupported_input"
    | "unsupported_output"
    | "raw_audio_persistence_forbidden"
    | "retention_policy_required"
    | "real_readiness_not_authorized"
    | "ready_for_non_effect_test";
};

const baseDecision = (mode: VoiceReadinessMode): VoiceReadinessDecision => ({
  accepted: false,
  ready: false,
  mode,
  channel: VOICE_CHANNEL,
  input: VOICE_INPUT,
  output: VOICE_OUTPUT,
  rawAudioPersistence: VOICE_RAW_AUDIO_PERSISTENCE,
  retentionYears: VOICE_RETENTION_YEARS,
  dispatch: "BLOCKED",
  effect: "NONE",
  reason: "ready_for_non_effect_test",
});

export function assessVoiceReadiness(request: VoiceReadinessRequest): VoiceReadinessDecision {
  const decision = baseDecision(request.mode);

  if (request.channel !== VOICE_CHANNEL) return { ...decision, reason: "unsupported_channel" };
  if (request.input !== VOICE_INPUT) return { ...decision, reason: "unsupported_input" };
  if (request.output !== VOICE_OUTPUT) return { ...decision, reason: "unsupported_output" };
  if (request.hasRawAudioPersistence === true) {
    return { ...decision, reason: "raw_audio_persistence_forbidden" };
  }
  if (request.retentionYears !== undefined && request.retentionYears !== VOICE_RETENTION_YEARS) {
    return { ...decision, reason: "retention_policy_required" };
  }
  if (request.mode === "real") return { ...decision, reason: "real_readiness_not_authorized" };

  return { ...decision, accepted: true, ready: true };
}

/** Execution is intentionally inert: this contract never dispatches audio or text. */
export function executeVoiceReadiness(request: VoiceReadinessRequest): VoiceReadinessDecision {
  return assessVoiceReadiness(request);
}
