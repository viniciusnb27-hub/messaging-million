import { describe, expect, it } from "vitest";

import {
  assessVoiceReadiness,
  executeVoiceReadiness,
  VOICE_RAW_AUDIO_PERSISTENCE,
  VOICE_READINESS_MODES,
  VOICE_RETENTION_YEARS,
} from "../../src/lib/eva/unified/voice";

const validRequest = (mode: (typeof VOICE_READINESS_MODES)[number]) => ({
  channel: "whatsapp",
  input: "audio",
  output: "text",
  mode,
});

describe("EVA unified Voice/ElevenLabs readiness contract", () => {
  it("models WhatsApp audio-to-text without accepting raw audio persistence", () => {
    expect(VOICE_RAW_AUDIO_PERSISTENCE).toBe("forbidden");
    expect(VOICE_RETENTION_YEARS).toBe(5);
    expect(assessVoiceReadiness(validRequest("fake"))).toMatchObject({
      accepted: true,
      ready: true,
      channel: "whatsapp",
      input: "audio",
      output: "text",
      rawAudioPersistence: "forbidden",
      retentionYears: 5,
      dispatch: "BLOCKED",
      effect: "NONE",
    });
  });

  it.each(["fake", "shadow"] as const)("accepts %s as non-effect readiness", (mode) => {
    expect(assessVoiceReadiness(validRequest(mode))).toMatchObject({
      accepted: true,
      ready: true,
      mode,
      dispatch: "BLOCKED",
      effect: "NONE",
    });
  });

  it("keeps real readiness and dispatch fail-closed", () => {
    const result = assessVoiceReadiness(validRequest("real"));
    expect(result).toMatchObject({
      accepted: false,
      ready: false,
      reason: "real_readiness_not_authorized",
      dispatch: "BLOCKED",
      effect: "NONE",
    });
  });

  it.each([
    ["channel", { ...validRequest("fake"), channel: "telegram" }, "unsupported_channel"],
    ["input", { ...validRequest("fake"), input: "text" }, "unsupported_input"],
    ["output", { ...validRequest("fake"), output: "audio" }, "unsupported_output"],
    [
      "audio persistence",
      { ...validRequest("fake"), hasRawAudioPersistence: true },
      "raw_audio_persistence_forbidden",
    ],
    ["retention", { ...validRequest("fake"), retentionYears: 1 }, "retention_policy_required"],
  ] as const)("rejects invalid %s without effects", (_label, request, reason) => {
    expect(assessVoiceReadiness(request)).toMatchObject({
      accepted: false,
      ready: false,
      reason,
      dispatch: "BLOCKED",
      effect: "NONE",
    });
  });

  it("keeps execution identical to the pure assessment", () => {
    const request = { ...validRequest("shadow"), retentionYears: 5 };
    expect(executeVoiceReadiness(request)).toEqual(assessVoiceReadiness(request));
  });
});
