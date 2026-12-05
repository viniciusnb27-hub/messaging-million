// C-Level renderer for product-scoped canonical responses. It never accepts
// arbitrary text, a provider key, a voice id or a customer identifier.
import {
  createServiceClient,
  errorResponse,
  handlePreflight,
  HttpError,
  jsonResponse,
  readValidatedJson,
  requirePost,
  requireUser,
  z,
} from "../_shared/request-security.ts";
import {
  ELEVENLABS_TTS_MODEL_V4,
  ELEVENLABS_TTS_OUTPUT_FORMAT,
  generateSpeechWithElevenLabs,
} from "../_shared/elevenlabs-tts.ts";
import {
  dataUrlToBytes,
  parseElevenLabsVoices,
  parseVoiceEconomySettings,
  VOICE_LIBRARY_BUCKET,
  VOICE_SAMPLE_TEXT,
} from "../_shared/voice-economy.ts";
import { resolveVoiceDevice, type VoiceDeviceClient } from "../_shared/voice-device.ts";

const schema = z.discriminatedUnion("action", [
  z
    .object({
      action: z.literal("render_mobimedical_library"),
      empresa_id: z.string().uuid().optional(),
      device_id: z.string().uuid().optional(),
      reason: z.string().trim().min(8).max(240),
    })
    .strict(),
  z.object({ action: z.literal("list_voices") }).strict(),
  z
    .object({
      action: z.literal("voice_sample"),
      voice_id: z.string().regex(/^[A-Za-z0-9_-]{8,80}$/),
    })
    .strict(),
  z.object({ action: z.literal("preview"), item_id: z.string().uuid() }).strict(),
]);

function decodeDataUrl(value: string): Uint8Array {
  const base64 = value.split(",", 2)[1];
  if (!base64) throw new HttpError(502, "voice_library_invalid_audio", "Áudio inválido.");
  const binary = atob(base64);
  return Uint8Array.from(binary, (char) => char.charCodeAt(0));
}

async function sha256(bytes: Uint8Array): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new Uint8Array(bytes).buffer);
  return Array.from(new Uint8Array(digest), (item) => item.toString(16).padStart(2, "0")).join("");
}

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  try {
    requirePost(request);
    const actor = await requireUser(request);
    const input = await readValidatedJson(request, schema);
    const service = createServiceClient();
    // Public service-role wrappers: the private schema is not exposed by PostgREST.
    const { data: owner, error: ownerError } = await service.rpc("eva_service_is_c_level_owner", {
      p_user_id: actor.id,
    });
    if (ownerError || owner !== true) {
      throw new HttpError(
        403,
        "eva_c_level_owner_required",
        "Controle restrito ao proprietário C-Level da EVA.",
      );
    }

    if (input.action === "list_voices") {
      const apiKey = Deno.env.get("ELEVENLABS_API_KEY")?.trim();
      if (!apiKey)
        throw new HttpError(409, "voice_provider_not_configured", "ElevenLabs não configurada.");
      let response: Response;
      try {
        response = await fetch("https://api.elevenlabs.io/v1/voices", {
          headers: { "xi-api-key": apiKey },
          signal: AbortSignal.timeout(15_000),
        });
      } catch {
        throw new HttpError(502, "voice_provider_unavailable", "Não consegui consultar as vozes.");
      }
      if (!response.ok)
        throw new HttpError(502, "voice_provider_rejected", "Não consegui consultar as vozes.");
      const voices = parseElevenLabsVoices(await response.json()).slice(0, 100);
      return jsonResponse(request, 200, { ok: true, action: input.action, voices });
    }

    if (input.action === "voice_sample") {
      const samplePath = `_samples/${input.voice_id}.ogg`;
      const bucket = service.storage.from(VOICE_LIBRARY_BUCKET);
      const { data: existing } = await bucket.list("_samples", { search: `${input.voice_id}.ogg` });
      let cached = (existing ?? []).some((file) => file.name === `${input.voice_id}.ogg`);
      if (!cached) {
        const speech = await generateSpeechWithElevenLabs({
          idempotencyKey: `voice-sample:${input.voice_id}`,
          text: VOICE_SAMPLE_TEXT,
          voiceId: input.voice_id,
          modelId: ELEVENLABS_TTS_MODEL_V4,
          outputFormat: ELEVENLABS_TTS_OUTPUT_FORMAT,
          maxTextChars: 240,
          networkAllowed: true,
          evaPlatformApiKey: Deno.env.get("ELEVENLABS_API_KEY"),
          zeroRetention: Deno.env.get("ELEVENLABS_ZERO_RETENTION_MODE") === "true",
        });
        if (speech.status !== "succeeded")
          throw new HttpError(502, "voice_sample_failed", "Não consegui gerar a amostra.");
        const { error: uploadError } = await bucket.upload(
          samplePath,
          dataUrlToBytes(speech.audioDataUrl),
          { contentType: "audio/ogg", upsert: true },
        );
        if (uploadError)
          throw new HttpError(
            503,
            "voice_sample_storage_failed",
            "Não consegui guardar a amostra.",
          );
        cached = false;
      }
      const { data: signed, error: signError } = await bucket.createSignedUrl(samplePath, 300);
      if (signError || !signed?.signedUrl)
        throw new HttpError(503, "voice_sample_unavailable", "Amostra indisponível.");
      return jsonResponse(request, 200, {
        ok: true,
        action: input.action,
        url: signed.signedUrl,
        cached,
      });
    }

    if (input.action === "preview") {
      const { data: path, error: pathError } = await service.rpc("eva_voice_library_item_audio", {
        p_item_id: input.item_id,
      });
      if (pathError || typeof path !== "string" || !path)
        throw new HttpError(
          404,
          "voice_library_audio_missing",
          "Esta resposta ainda não tem áudio.",
        );
      const { data: signed, error: signError } = await service.storage
        .from(VOICE_LIBRARY_BUCKET)
        .createSignedUrl(path, 300);
      if (signError || !signed?.signedUrl)
        throw new HttpError(503, "voice_library_audio_unavailable", "Áudio indisponível.");
      return jsonResponse(request, 200, { ok: true, action: input.action, url: signed.signedUrl });
    }

    const { data: product, error: productError } = await service
      .from("eva_products")
      .select("id")
      .eq("code", "MOBIMEDICAL")
      .eq("status", "active")
      .maybeSingle();
    if (productError || !product?.id)
      throw new HttpError(409, "voice_library_product_unavailable", "Produto indisponível.");

    // Flag eva.voz_todos_chips desligada (ou sem empresa_id): canário antigo no Chip06.
    const target = await resolveVoiceDevice(service as unknown as VoiceDeviceClient, {
      empresaId: input.empresa_id,
      deviceId: input.device_id,
    });
    if (!target.ok)
      throw new HttpError(409, "voice_library_policy_unavailable", "Política de voz indisponível.");
    const device = { id: target.deviceId };
    const assignment = { empresa_id: target.empresaId };
    const { data: policy, error: policyError } = await service.rpc("eva_voice_reply_resolve", {
      p_empresa_id: assignment.empresa_id,
      p_device_id: device.id,
    });
    if (policyError || policy?.enabled !== true)
      throw new HttpError(409, "voice_library_policy_disabled", "Voz não está habilitada.");

    const { data: economySettings } = await service.rpc("eva_voice_economy_settings_read", {
      p_empresa_id: assignment.empresa_id,
    });
    if (!parseVoiceEconomySettings(economySettings).voiceChosen)
      throw new HttpError(409, "voice_not_chosen", "Escolha a voz antes de gerar a biblioteca.");

    const { data: items, error: itemsError } = await service.rpc(
      "eva_voice_library_pending_items",
      { p_product_id: product.id },
    );
    if (itemsError)
      throw new HttpError(503, "voice_library_unavailable", "Biblioteca indisponível.");

    let rendered = 0;
    let failed = 0;
    const pending = (Array.isArray(items) ? items : []) as Array<{
      id: string;
      intent_code: string;
      approved_text: string;
      content_sha256: string;
    }>;
    for (const item of pending) {
      const speech = await generateSpeechWithElevenLabs({
        idempotencyKey: `voice-library:${item.id}:${item.content_sha256}`,
        text: item.approved_text,
        voiceId: String(policy.voiceId ?? ""),
        modelId: String(policy.modelId ?? ""),
        outputFormat: String(policy.outputFormat ?? ""),
        maxTextChars: 240,
        networkAllowed: true,
        evaPlatformApiKey: Deno.env.get("ELEVENLABS_API_KEY"),
        zeroRetention: Deno.env.get("ELEVENLABS_ZERO_RETENTION_MODE") === "true",
      });
      if (speech.status !== "succeeded") {
        failed += 1;
        await service.rpc("eva_voice_library_record_render", {
          p_item_id: item.id,
          p_status: "failed",
          p_failure_code: speech.reason,
        });
        continue;
      }
      const bytes = decodeDataUrl(speech.audioDataUrl);
      const audioSha = await sha256(bytes);
      const objectPath = `MOBIMEDICAL/${item.intent_code}/${item.content_sha256}.ogg`;
      const { error: uploadError } = await service.storage
        .from("eva-voice-library")
        .upload(objectPath, bytes, {
          contentType: "audio/ogg",
          upsert: true,
        });
      bytes.fill(0);
      if (uploadError) {
        failed += 1;
        await service.rpc("eva_voice_library_record_render", {
          p_item_id: item.id,
          p_status: "failed",
          p_failure_code: "storage_upload_failed",
        });
        continue;
      }
      const { error: updateError } = await service.rpc("eva_voice_library_record_render", {
        p_item_id: item.id,
        p_status: "ready",
        p_voice_id: String(policy.voiceId),
        p_voice_model: speech.modelId,
        p_audio_object_path: objectPath,
        p_audio_sha256: audioSha,
        p_audio_byte_length: speech.byteLength,
        p_generated_by: actor.id,
      });
      if (updateError)
        throw new HttpError(
          503,
          "voice_library_persistence_failed",
          "Recibo de áudio não persistido.",
        );
      rendered += 1;
    }
    return jsonResponse(request, 200, {
      ok: true,
      action: input.action,
      rendered,
      failed,
      external_effects: "elevenlabs_tts_only",
    });
  } catch (error) {
    return errorResponse(request, error);
  }
});
