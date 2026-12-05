import { describe, expect, it } from "vitest";

import {
  DEFAULT_VOICE_TRANSCRIPTION_MAX_BYTES,
  transcribeInboundVoice,
  voiceTranscriptInboxContent,
} from "../../supabase/functions/_shared/voice-transcription.ts";

describe("fake voice transcription contract", () => {
  it("is disabled by default and never returns a transcript", () => {
    const result = transcribeInboundVoice({ idempotencyKey: "event-123", mimeType: "audio/ogg" });

    expect(result).toMatchObject({
      provider: "fake",
      status: "skipped",
      reason: "tenant_disabled",
      transcript: null,
    });
    expect(voiceTranscriptInboxContent(result)).toBe("[Áudio recebido — transcrição desativada]");
  });

  it("is deterministic when a future tenant rollout explicitly enables it", () => {
    const request = { idempotencyKey: "event_123", mimeType: "audio/ogg", enabled: true };
    expect(transcribeInboundVoice(request)).toEqual(transcribeInboundVoice(request));
    expect(transcribeInboundVoice(request)).toMatchObject({
      status: "succeeded",
      provider: "fake",
    });
  });

  it.each([
    [
      { idempotencyKey: "event", mimeType: "application/pdf", enabled: true },
      "unsupported_mime_type",
    ],
    [
      {
        idempotencyKey: "event",
        mimeType: "audio/ogg",
        byteLength: DEFAULT_VOICE_TRANSCRIPTION_MAX_BYTES + 1,
        enabled: true,
      },
      "media_too_large",
    ],
  ])("rejects invalid future input", (request, reason) => {
    expect(transcribeInboundVoice(request)).toMatchObject({ status: "failed", reason });
  });
});
