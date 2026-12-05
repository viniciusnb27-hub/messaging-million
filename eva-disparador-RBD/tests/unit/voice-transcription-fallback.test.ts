import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("voice transcription fallback", () => {
  it("uses the existing idempotent canonical agent queue, never an audio-specific queue", async () => {
    const inbound = await readProjectFile("supabase/functions/_shared/inbound.ts");
    const fallback = inbound.slice(
      inbound.indexOf("export async function enqueueDeferredInboundMessage"),
      inbound.indexOf("async function resolveInboundRoute"),
    );
    expect(fallback).toContain("deferred.deferred !== true");
    expect(fallback).toContain("missing canonical routing references");
    expect(fallback).toContain("enqueueInboundMessageJob");
    expect(fallback).not.toContain("voice_");
  });

  it("keeps non-canary audio on the existing canonical queue for both providers", async () => {
    const [evolution, uazapi] = await Promise.all([
      readProjectFile("supabase/functions/evolution-webhook/index.ts"),
      readProjectFile("supabase/functions/uazapi-webhook/index.ts"),
    ]);
    for (const source of [evolution, uazapi]) {
      expect(source).toContain("enqueueDeferredInboundMessage");
      expect(source).toContain("voice_capture_not_eligible");
      expect(source).toContain("voice_fallback_queued");
      expect(source).toContain("deferAgentMessageEnqueue:");
    }
  });

  it("uses the bounded platform maximum only when UAZAPI omits audio size metadata", async () => {
    const source = await readProjectFile("supabase/functions/uazapi-webhook/index.ts");
    expect(source).toContain(
      'import { DEFAULT_VOICE_TRANSCRIPTION_MAX_BYTES } from "../_shared/voice-transcription.ts"',
    );
    expect(source).toContain("function resolveUazapiAudioByteLength");
    expect(source).toContain("asRecord(nestedMessage.audioMessage).fileLength");
    expect(source).toContain("asRecord(message.audioMessage).fileLength");
    expect(source).toContain("asRecord(message.audio).fileLength");
    expect(source).toContain("if (declared === undefined)");
    expect(source).toContain("return DEFAULT_VOICE_TRANSCRIPTION_MAX_BYTES");
    expect(source).toContain("Number(candidate) <= DEFAULT_VOICE_TRANSCRIPTION_MAX_BYTES");
  });
});
