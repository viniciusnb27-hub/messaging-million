import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("voice transcription Edge worker contract", () => {
  it("is internal-only and consumes the sealed scoped egress only after a successful provider attempt", async () => {
    const source = await readProjectFile("supabase/functions/voice-transcription-worker/index.ts");

    expect(source).toContain("requireInternalOrServiceRoleRequest(request)");
    expect(source).toContain('"eva_voice_transcription_service_claim_jobs"');
    expect(source).toContain('"eva_voice_claim_durable_uazapi_jobs"');
    expect(source).toMatch(/\.rpc\(\s*"eva_voice_transcription_service_egress_consume"/);
    expect(source.indexOf("eva_voice_transcription_service_egress_consume")).toBeGreaterThan(
      source.indexOf("await transcribeWithElevenLabs("),
    );
    expect(source).toContain("EVA_VOICE_EVOLUTION_MEDIA_FETCH_ENABLED");
    expect(source).toContain("EVA_VOICE_EVOLUTION_API_VERSION");
    expect(source).toContain("/chat/getBase64FromMediaMessage/");
    expect(source).toContain("apikey: runtime.apiToken");
  });

  it("accepts an ephemeral envelope or the private UAZAPI retry reference, never a media URL", async () => {
    const source = await readProjectFile("supabase/functions/voice-transcription-worker/index.ts");

    expect(source).toContain("media_envelopes");
    expect(source).toContain("evolution_message");
    expect(source).toContain("private_media_envelope_missing");
    expect(source).toContain("durableUazapiEnvelope");
    expect(source).toContain("provider_message_reference");
    expect(source).not.toMatch(/media_(url|base64)\s*:/i);
    expect(source).not.toMatch(/audio_(url|base64|bytes)\s*:/i);
    expect(source).not.toContain("message_delivery_outbox");
    expect(source).not.toMatch(/send(Text|Media|Message)\s*\(/);
  });

  it("rechecks live human authority immediately before the existing enqueue", async () => {
    const source = await readProjectFile("supabase/functions/voice-transcription-worker/index.ts");
    const recheck = source.indexOf("liveConversation");
    const enqueue = source.indexOf("await enqueueAgentMessageJob");

    expect(recheck).toBeGreaterThan(0);
    expect(enqueue).toBeGreaterThan(recheck);
    expect(source.slice(recheck, enqueue)).toContain("agent_paused");
    expect(source.slice(recheck, enqueue)).toContain('status !== "active"');
    expect(source).toContain("prepareVoiceTranscriptAgentMessage");
    expect(source).toContain("decodeEvolutionMediaResponse");
    expect(source).toContain("transcribeWithElevenLabs");
  });

  it("registers the internal no-JWT boundary in config and inventory", async () => {
    const [config, inventory] = await Promise.all([
      readProjectFile("supabase/config.toml"),
      readProjectFile("supabase/functions/inventory.extensions.json"),
    ]);

    expect(config).toContain("[functions.voice-transcription-worker]\nverify_jwt = false");
    expect(inventory).toContain('"voice-transcription-worker"');
    expect(inventory).toContain('"auth_mode": "internal_secret"');
  });
});
