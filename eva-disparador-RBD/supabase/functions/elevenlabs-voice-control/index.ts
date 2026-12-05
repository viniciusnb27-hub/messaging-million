// Authenticated control plane for the one EVA-platform ElevenLabs integration.
// The caller can never provide or read the provider credential. empresa/device
// identify only the isolated inbound-message scope.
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
import { canonicalBrazilianWhatsAppPhone } from "../_shared/phone.ts";
import { sha256Hex } from "../_shared/hash.ts";
import { resolveVoiceDevice, type VoiceDeviceClient } from "../_shared/voice-device.ts";

const prepareSchema = z
  .object({
    action: z.literal("prepare"),
    empresa_id: z.string().uuid(),
    device_id: z.string().uuid(),
    idempotency_key_hash: z.string().regex(/^[0-9a-f]{64}$/),
    synthetic_audio_sha256: z.string().regex(/^[0-9a-f]{64}$/),
    max_attempts: z.number().int().min(1).max(3).default(1),
    reason: z.string().trim().min(2).max(240),
  })
  .strict();

const armSchema = z
  .object({
    action: z.literal("arm"),
    authorization_id: z.string().uuid(),
    preflight_sha: z.string().regex(/^[0-9a-f]{40}$/),
    evidence_hash: z.string().regex(/^[0-9a-f]{64}$/),
  })
  .strict();
const nextInboundSchema = z
  .object({
    action: z.literal("arm_next_inbound"),
    empresa_id: z.string().uuid(),
    destination_phone: z.string().trim().min(8).max(24),
    device_id: z.string().uuid().optional(),
    reason: z.string().trim().min(2).max(240),
  })
  .strict();
const reactiveReplySchema = z
  .object({
    action: z.literal("authorize_one_reactive_reply"),
    empresa_id: z.string().uuid(),
    destination_phone: z.string().trim().min(8).max(24),
    device_id: z.string().uuid().optional(),
    reason: z.string().trim().min(8).max(240),
  })
  .strict();

const revokeSchema = z
  .object({
    action: z.literal("revoke"),
    authorization_id: z.string().uuid(),
    reason: z.string().trim().min(2).max(240),
  })
  .strict();

const requestSchema = z.discriminatedUnion("action", [
  prepareSchema,
  armSchema,
  nextInboundSchema,
  reactiveReplySchema,
  revokeSchema,
]);

function controlError(error: { code?: string } | null): HttpError {
  if (error?.code === "42501") {
    return new HttpError(
      403,
      "eva_c_level_owner_required",
      "Controle restrito ao proprietário C-Level da EVA.",
    );
  }
  if (error?.code === "22023") {
    return new HttpError(422, "voice_control_scope_invalid", "Escopo de voz inválido.");
  }
  if (error?.code === "55000") {
    return new HttpError(409, "voice_control_conflict", "O escopo de voz foi alterado.");
  }
  return new HttpError(503, "voice_control_unavailable", "Controle de voz indisponível.");
}

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;

  try {
    requirePost(request);
    const actor = await requireUser(request);
    const input = await readValidatedJson(request, requestSchema);
    const service = createServiceClient();

    if (input.action === "arm_next_inbound") {
      const destinationPhone = canonicalBrazilianWhatsAppPhone(input.destination_phone);
      if (!destinationPhone) {
        throw new HttpError(422, "voice_control_scope_invalid", "Número de teste inválido.");
      }
      // Flag eva.voz_todos_chips desligada: canário antigo no Chip06. Ligada: a EVA escolhe o chip
      // conectado da empresa (o pedido, o da conversa de teste ou o único conectado).
      const phoneHash = await sha256Hex(destinationPhone);
      const target = await resolveVoiceDevice(service as unknown as VoiceDeviceClient, {
        empresaId: input.empresa_id,
        deviceId: input.device_id,
        phoneHash,
      });
      if (!target.ok) {
        throw new HttpError(
          409,
          "voice_control_conflict",
          "Chip indisponível para o teste de voz.",
        );
      }
      const device = { id: target.deviceId };
      const assignment = { empresa_id: target.empresaId };
      // PostgreSQL identifiers are limited to 63 bytes. The reviewed
      // `..._for_actor_by_phone` declaration is exposed by PostgREST under
      // this 63-character name; p_phone_hash selects the text overload.
      const { data, error } = await service.rpc(
        "eva_voice_transcription_arm_next_inbound_conversation_for_actor",
        {
          p_actor_user_id: actor.id,
          p_empresa_id: assignment.empresa_id,
          p_device_id: device.id,
          p_phone_hash: phoneHash,
          p_ttl_seconds: 900,
          p_reason: input.reason,
        },
      );
      if (error || typeof data !== "string") throw controlError(error);
      return jsonResponse(request, 200, {
        ok: true,
        action: input.action,
        authorization_id: data,
        state: "armed",
        external_effects: false,
      });
    }

    if (input.action === "authorize_one_reactive_reply") {
      const destinationPhone = canonicalBrazilianWhatsAppPhone(input.destination_phone);
      if (!destinationPhone) {
        throw new HttpError(422, "voice_control_scope_invalid", "Número de teste inválido.");
      }
      const phoneHash = await sha256Hex(destinationPhone);
      const target = await resolveVoiceDevice(service as unknown as VoiceDeviceClient, {
        empresaId: input.empresa_id,
        deviceId: input.device_id,
        phoneHash,
      });
      if (!target.ok) {
        throw new HttpError(
          409,
          "voice_control_conflict",
          "Chip indisponível para o teste de voz.",
        );
      }
      const { data, error } = await service.rpc(
        "eva_voice_authorize_one_reactive_reply_for_actor",
        {
          p_actor_user_id: actor.id,
          p_empresa_id: target.empresaId,
          p_device_id: target.deviceId,
          p_phone_hash: phoneHash,
          p_ttl_seconds: 900,
          p_reason: input.reason,
        },
      );
      if (error || typeof data !== "string") throw controlError(error);
      return jsonResponse(request, 200, {
        ok: true,
        action: input.action,
        authorization_id: data,
        state: "armed",
        max_replies: 1,
        external_effects: "requires_existing_whatsapp_agent_reply_gate",
      });
    }

    if (input.action === "prepare") {
      // Public service-role wrapper: the private schema is not exposed by PostgREST.
      const { data, error } = await service.rpc("eva_voice_egress_prepare_for_actor", {
        p_actor_user_id: actor.id,
        p_empresa_id: input.empresa_id,
        p_device_id: input.device_id,
        p_idempotency_key_hash: input.idempotency_key_hash,
        p_synthetic_audio_sha256: input.synthetic_audio_sha256,
        p_max_attempts: input.max_attempts,
        p_reason: input.reason,
      });
      if (error || typeof data !== "string") throw controlError(error);
      return jsonResponse(request, 200, {
        ok: true,
        action: "prepare",
        authorization_id: data,
        state: "draft",
        provider_authority: "eva_platform",
        external_effects: false,
      });
    }

    if (input.action === "arm") {
      // Public service-role wrapper: the private schema is not exposed by PostgREST.
      const { data, error } = await service.rpc("eva_voice_egress_arm_for_actor", {
        p_actor_user_id: actor.id,
        p_authorization_id: input.authorization_id,
        p_preflight_sha: input.preflight_sha,
        p_evidence_hash: input.evidence_hash,
      });
      if (error) throw controlError(error);
      if (data !== true)
        throw new HttpError(409, "voice_control_conflict", "Autorização não armada.");
      return jsonResponse(request, 200, {
        ok: true,
        action: "arm",
        authorization_id: input.authorization_id,
        state: "armed",
        provider_authority: "eva_platform",
        external_effects: false,
      });
    }

    const { data, error } = await service.rpc("eva_voice_egress_revoke_for_actor", {
      p_actor_user_id: actor.id,
      p_authorization_id: input.authorization_id,
      p_reason: input.reason,
    });
    if (error) throw controlError(error);
    if (data !== true)
      throw new HttpError(409, "voice_control_conflict", "Autorização não revogada.");
    return jsonResponse(request, 200, {
      ok: true,
      action: "revoke",
      authorization_id: input.authorization_id,
      state: "revoked",
      provider_authority: "eva_platform",
      external_effects: false,
    });
  } catch (error) {
    return errorResponse(request, error);
  }
});
