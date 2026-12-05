import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("private Evolution voice phase 2 contract", () => {
  it("routes authenticated UAZAPI audio through the same central EVA worker without retaining a locator", async () => {
    const [webhook, worker, capture] = await Promise.all([
      readProjectFile("supabase/functions/uazapi-webhook/index.ts"),
      readProjectFile("supabase/functions/voice-transcription-worker/index.ts"),
      readProjectFile("supabase/functions/_shared/voice-transcription-capture.ts"),
    ]);

    expect(webhook).toContain('provider: "uazapi"');
    expect(webhook).toContain("deferAgentMessageEnqueue: isAudio");
    expect(webhook).toMatch(/const mediaUrl = isAudio\s*\? null/);
    expect(webhook).toContain("providerMessageReference: externalMessageId");
    expect(webhook).toContain("uazapi_webhook_voice_job_captured");
    expect(webhook).not.toContain('functions.invoke("voice-transcription-worker"');
    expect(worker).toContain("EVA_VOICE_UAZAPI_MEDIA_FETCH_ENABLED");
    expect(worker).toContain("EVA_VOICE_UAZAPI_API_VERSION");
    expect(worker).toContain("`${runtime.origin}/message/download`");
    expect(worker).toContain("return_link: false");
    expect(worker).toContain("transcribe: false");
    expect(capture).toContain('"evolution" | "uazapi"');
    expect(capture).toContain("`${input.provider}:${input.deviceId}:${input.externalMessageId}`");
  });

  it("keeps media acquisition and provider egress out of the inbound webhook", async () => {
    const webhook = await readProjectFile("supabase/functions/evolution-webhook/index.ts");

    expect(webhook).not.toMatch(/fetch\s*\(/);
    expect(webhook).not.toContain("getBase64FromMediaMessage");
    expect(webhook).not.toContain("api.elevenlabs.io");
    expect(webhook).not.toMatch(/xi-api-key|ELEVENLABS_API_KEY|LOVABLE_API_KEY/);
    expect(webhook).toContain('mediaType = "audio"');
  });

  it("defers audio to the private worker instead of enqueueing the AI job inline", async () => {
    const [webhook, capture] = await Promise.all([
      readProjectFile("supabase/functions/evolution-webhook/index.ts"),
      readProjectFile("supabase/functions/_shared/voice-transcription-capture.ts"),
    ]);

    // The option name may evolve with the existing inbound contract, but the
    // audio branch must explicitly carry a defer/skip decision to prevent the
    // placeholder audio message from entering process-message before Scribe.
    expect(webhook).toMatch(
      /(deferAgentMessageEnqueue|skipAgentMessageEnqueue|enqueueAgentMessage\s*:\s*false)/,
    );
    expect(capture).toMatch(/rpc\(\s*"eva_voice_transcription_service_capture_job"/);
    expect(capture).toMatch(/rpc\(\s*"eva_voice_capture_resolve_conversation"/);
    expect(capture).toMatch(/rpc\(\s*"eva_voice_transcription_service_link_job"/);
    expect(webhook).toMatch(/functions\.invoke\(\s*"voice-transcription-worker"/);
    expect(webhook).toContain("evolution_message: asRecord(msg)");
    expect(webhook).toContain("const mediaUrl = null");
    expect(capture).not.toMatch(
      /evolution_message|audio_(bytes|base64|url)|media_(bytes|base64|url)/i,
    );
  });

  it("uses the private media decoder and Scribe, then the existing message-job path", async () => {
    const worker = await readProjectFile("supabase/functions/voice-transcription-worker/index.ts");

    expect(worker).toContain("decodeEvolutionMediaResponse");
    expect(worker).toContain("transcribeWithElevenLabs");
    expect(worker).toContain("prepareVoiceTranscriptAgentMessage");
    expect(worker).toContain('rpc("enqueue_agent_message_job"');
    expect(worker).toContain("sealed private job relation");

    // Voice understanding may produce text, but it must not acquire an
    // outbound effect capability as part of transcription.
    expect(worker).not.toMatch(/message_delivery_outbox|sendText|sendMedia|sendMessage\s*\(/);
    expect(worker).not.toMatch(/EXTERNAL_EFFECTS\s*=\s*true|externalEffectsEnabled\s*:\s*true/);
  });

  it("preserves text/audio convergence at the existing agent-message boundary", async () => {
    const worker = await readProjectFile("supabase/functions/voice-transcription-worker/index.ts");
    const handoff = await readProjectFile(
      "supabase/functions/_shared/voice-transcription-worker.ts",
    );

    expect(worker).toContain("prepareVoiceTranscriptAgentMessage");
    expect(handoff).toContain("content: `[Áudio transcrito]\\n${transcript}`");
    expect(handoff).toContain("incomingMessageId");
    expect(handoff).toContain("conversationId");
    expect(handoff).toContain("agentId");
    expect(handoff).toContain("deviceId");
  });

  it("arms the next inbound test audio without accepting a browser hash or device", async () => {
    const control = await readProjectFile("supabase/functions/elevenlabs-voice-control/index.ts");
    expect(control).toContain('action: z.literal("arm_next_inbound")');
    expect(control).toContain("destination_phone: z.string()");
    expect(control).toContain("destination_phone: z.string()");
    expect(control).toContain("resolveVoiceDevice");
    expect(await readProjectFile("supabase/functions/_shared/voice-device.ts")).toContain(
      'ilike("instance_name", "chip06")',
    );
    expect(control).toContain("p_phone_hash: phoneHash");
    expect(control).not.toMatch(/nextInboundSchema[\s\S]{0,500}idempotency_key_hash/);
    // device_id é opcional e só vale depois que o resolvedor confere empresa, UAZAPI e conexão.
    expect(control).toMatch(
      /nextInboundSchema[\s\S]{0,500}device_id: z\.string\(\)\.uuid\(\)\.optional\(\)/,
    );
  });
});
