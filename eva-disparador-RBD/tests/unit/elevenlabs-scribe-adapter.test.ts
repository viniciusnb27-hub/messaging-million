import { describe, expect, it, vi } from "vitest";

import {
  ELEVENLABS_SCRIBE_MODEL,
  ELEVENLABS_SPEECH_TO_TEXT_URL,
  transcribeWithElevenLabs,
} from "../../supabase/functions/_shared/elevenlabs-scribe.ts";

const audio = new Blob(["synthetic audio only"], { type: "audio/ogg" });

describe("ElevenLabs Scribe server adapter", () => {
  it("fails closed before any provider request when network is disabled", async () => {
    const transport = vi.fn();
    await expect(
      transcribeWithElevenLabs(
        { idempotencyKey: "voice-1", audio, mimeType: "audio/ogg", networkAllowed: false },
        transport,
      ),
    ).resolves.toEqual({ status: "skipped", reason: "provider_network_disabled" });
    expect(transport).not.toHaveBeenCalled();
  });

  it("sends only server-side multipart audio after an explicit network gate", async () => {
    const transport = vi
      .fn()
      .mockResolvedValue(
        new Response(JSON.stringify({ text: "transcrição sintética" }), { status: 200 }),
      );
    const result = await transcribeWithElevenLabs(
      {
        idempotencyKey: "voice-2",
        audio,
        mimeType: "audio/ogg",
        networkAllowed: true,
        evaPlatformApiKey: "server-only-test-key",
      },
      transport,
    );

    expect(result).toEqual({
      status: "succeeded",
      transcript: "transcrição sintética",
      modelId: ELEVENLABS_SCRIBE_MODEL,
    });
    expect(transport).toHaveBeenCalledWith(
      ELEVENLABS_SPEECH_TO_TEXT_URL,
      expect.objectContaining({
        method: "POST",
        headers: { "xi-api-key": "server-only-test-key" },
        signal: expect.any(AbortSignal),
      }),
    );
  });

  it("bounds provider work with an abortable timeout", async () => {
    const transport = vi.fn(
      (_input: RequestInfo | URL, init?: RequestInit) =>
        new Promise<Response>((_resolve, reject) => {
          init?.signal?.addEventListener("abort", () => reject(new Error("upstream hung")));
        }),
    );

    await expect(
      transcribeWithElevenLabs(
        {
          idempotencyKey: "voice-timeout",
          audio,
          mimeType: "audio/ogg",
          networkAllowed: true,
          evaPlatformApiKey: "server-only-test-key",
          timeoutMs: 1,
        },
        transport,
      ),
    ).resolves.toEqual({ status: "failed", reason: "provider_timeout" });
  });

  it("redacts transport failures and rejects oversized transcripts", async () => {
    const secretFailure = vi.fn().mockRejectedValue(new Error("provider key=do-not-expose"));
    await expect(
      transcribeWithElevenLabs(
        {
          idempotencyKey: "voice-redacted-error",
          audio,
          mimeType: "audio/ogg",
          networkAllowed: true,
          evaPlatformApiKey: "server-only-test-key",
        },
        secretFailure,
      ),
    ).resolves.toEqual({ status: "failed", reason: "provider_unavailable" });

    const oversizedTranscript = vi
      .fn()
      .mockResolvedValue(
        new Response(JSON.stringify({ text: "x".repeat(20_001) }), { status: 200 }),
      );
    await expect(
      transcribeWithElevenLabs(
        {
          idempotencyKey: "voice-oversized-transcript",
          audio,
          mimeType: "audio/ogg",
          networkAllowed: true,
          evaPlatformApiKey: "server-only-test-key",
        },
        oversizedTranscript,
      ),
    ).resolves.toEqual({ status: "failed", reason: "transcript_too_large" });
  });
});
