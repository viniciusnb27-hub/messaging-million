import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("EVA governed voice reply contract", () => {
  it("keeps the policy off by default and service-role/device scoped", async () => {
    const migration = await readProjectFile(
      "supabase/migrations/20260831013130_eva_voice_reply_mirror_inbound.sql",
    );
    expect(migration).toContain("'eva.voice_reply'");
    expect(migration).toMatch(/'eva\.voice_reply',\s*false/);
    expect(migration).toContain("p_mode <> 'mirror_inbound'");
    expect(migration).toContain("device_empresa_assignments");
    expect(migration).toContain("coalesce(auth.role(), '') <> 'service_role'");
    expect(migration).toContain("from public, anon, authenticated");
    expect(migration).not.toMatch(/ELEVENLABS_API_KEY|xi-api-key|audio_base64|audio_bytes/i);

    const backendManifest = await readProjectFile(
      "docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json",
    );
    expect(backendManifest).toContain('"governed_voice_reply_renderer"');
    expect(backendManifest).toContain('"20260831013130"');
    expect(backendManifest).toContain('"externalEffects": false');
  });

  it("mirrors only inbound audio and falls back to text before provider delivery", async () => {
    const processMessage = await readProjectFile("supabase/functions/process-message/index.ts");
    expect(processMessage).toContain('incomingResult.data?.media_type === "audio"');
    expect(processMessage).toContain('"eva_voice_reply_resolve"');
    expect(processMessage).toContain("generateSpeechWithElevenLabs");
    expect(processMessage).toContain("assertWhatsAppDeliveryAllowed");
    expect(processMessage).toContain("deliverEphemeralAudioMessage");
    expect(processMessage).toContain("return await sendAutomaticText(number, text)");
  });

  it("keeps native voice replies concise and commercially continuous", async () => {
    const context = await readProjectFile(
      "supabase/functions/_shared/agent-conversation-context.ts",
    );
    const processMessage = await readProjectFile("supabase/functions/process-message/index.ts");
    expect(context).toContain("no máximo 35 palavras e 240 caracteres");
    expect(context).toContain("responda a intenção atual");
    expect(context).toContain("um único próximo passo");
    expect(processMessage).toContain("if (incomingWasAudio)");
    expect(processMessage).toContain("NATIVE_VOICE_REPLY_STYLE_PROMPT");
  });

  it("reuses the outbox while never persisting generated audio", async () => {
    const delivery = await readProjectFile("supabase/functions/_shared/messageDelivery.ts");
    const start = delivery.indexOf("export async function deliverEphemeralAudioMessage");
    expect(start).toBeGreaterThan(0);
    const ephemeral = delivery.slice(start);
    expect(ephemeral).toContain("createOutbox");
    expect(ephemeral).toContain("reserveReactiveReplyDeliveryScope");
    expect(ephemeral).toContain('sendMedia(context.device, number, audioDataUrl, "ptt", "")');
    expect(ephemeral).toContain("mediaUrl: null");
    expect(ephemeral).not.toContain(".upload(");
    expect(ephemeral).not.toContain("createSignedUrl");
  });
});
