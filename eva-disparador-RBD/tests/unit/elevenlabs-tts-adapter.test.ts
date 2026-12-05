import { describe, expect, it, vi } from "vitest";

import {
  ELEVENLABS_TTS_MODEL,
  ELEVENLABS_TTS_OUTPUT_FORMAT,
  generateSpeechWithElevenLabs,
} from "../../supabase/functions/_shared/elevenlabs-tts.ts";

const baseRequest = {
  idempotencyKey: "agent:job-1:tts",
  text: "Olá! Posso explicar os planos da MobiMedical.",
  voiceId: "voice_test_123",
  networkAllowed: true,
  evaPlatformApiKey: "server-only-test-key",
};

describe("ElevenLabs TTS server adapter", () => {
  it("fails closed before reading the provider when the network gate is disabled", async () => {
    const transport = vi.fn();
    await expect(
      generateSpeechWithElevenLabs(
        { ...baseRequest, networkAllowed: false, evaPlatformApiKey: null },
        transport,
      ),
    ).resolves.toEqual({ status: "skipped", reason: "provider_network_disabled" });
    expect(transport).not.toHaveBeenCalled();
  });

  it("returns ephemeral opus audio without exposing the platform secret", async () => {
    const transport = vi.fn().mockResolvedValue(
      new Response(new Uint8Array([79, 103, 103, 83]), {
        status: 200,
        headers: { "content-type": "audio/ogg" },
      }),
    );
    const result = await generateSpeechWithElevenLabs(
      { ...baseRequest, zeroRetention: true },
      transport,
    );

    expect(result).toEqual({
      status: "succeeded",
      audioDataUrl: "data:audio/ogg;base64,T2dnUw==",
      byteLength: 4,
      mimeType: "audio/ogg",
      modelId: ELEVENLABS_TTS_MODEL,
      outputFormat: ELEVENLABS_TTS_OUTPUT_FORMAT,
    });
    const [url, init] = transport.mock.calls[0];
    expect(String(url)).toContain("/v1/text-to-speech/voice_test_123");
    expect(String(url)).toContain(`output_format=${ELEVENLABS_TTS_OUTPUT_FORMAT}`);
    expect(String(url)).toContain("enable_logging=false");
    expect(init.headers).toEqual({
      "Content-Type": "application/json",
      "xi-api-key": "server-only-test-key",
    });
    expect(JSON.parse(String(init.body))).toEqual({
      text: baseRequest.text,
      model_id: ELEVENLABS_TTS_MODEL,
    });
    expect(JSON.stringify(result)).not.toContain("server-only-test-key");
  });

  it("falls back safely for oversized text and redacts provider failures", async () => {
    const transport = vi.fn();
    await expect(
      generateSpeechWithElevenLabs(
        { ...baseRequest, text: "x".repeat(601), maxTextChars: 600 },
        transport,
      ),
    ).resolves.toEqual({ status: "failed", reason: "text_too_large" });
    expect(transport).not.toHaveBeenCalled();

    const secretFailure = vi.fn().mockRejectedValue(new Error("key=server-only-test-key"));
    await expect(generateSpeechWithElevenLabs(baseRequest, secretFailure)).resolves.toEqual({
      status: "failed",
      reason: "provider_unavailable",
    });
  });
});
