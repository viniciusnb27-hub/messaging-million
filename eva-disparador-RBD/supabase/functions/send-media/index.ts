import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import { ProviderError } from "../_shared/whatsappProvider.ts";
import { deliverMediaMessage } from "../_shared/messageDelivery.ts";
import {
  corsHeaders as buildCorsHeaders,
  createServiceClient,
  createUserClient,
  getDeviceCredentials,
  handlePreflight,
  logEvent,
  requireUser,
} from "../_shared/request-security.ts";
import { failureLogger, failureReason } from "../_shared/failure-log.ts";
import { handleSendMedia } from "./handler.ts";

const fail = failureLogger("send-media");

// Envio manual de mídia segue o mesmo caminho do send-message: a conversa define o número e o
// chip (nunca o corpo da requisição), o atendimento humano precisa estar autorizado
// (eva_conversation_human_send_allowed) e a entrega passa pelo outbox (deliverMediaMessage)
// com idempotência, opt-out, blacklist e guarda de destino (conversation.contact_number).
serve(async (req) => {
  const corsHeaders = buildCorsHeaders(req);
  const preflight = handlePreflight(req);
  if (preflight) return preflight;
  const supabase = createServiceClient();
  return await handleSendMedia(req, {
    corsHeaders,
    requireUser,
    humanSendAllowed: async (request, conversationId) =>
      await createUserClient(request).rpc("eva_conversation_human_send_allowed", {
        p_conversation_id: conversationId,
      }),
    loadConversation: async (conversationId) =>
      await supabase
        .from("conversations")
        .select("id, contact_number, device_id, devices(id, provider, instance_name)")
        .eq("id", conversationId)
        .single(),
    getDeviceCredentials: (deviceId) => getDeviceCredentials(supabase, deviceId),
    deliverMedia: (input) =>
      deliverMediaMessage(
        {
          service: supabase,
          device: input.device as Parameters<typeof deliverMediaMessage>[0]["device"],
          conversationId: input.conversationId,
          source: "manual",
          idempotencyKey: input.idempotencyKey,
        },
        input.number,
        input.mediaUrl,
        input.mediaType,
        input.caption,
      ),
    fail,
    failureReason,
    onError: (error) => {
      const providerError = error instanceof ProviderError ? error : null;
      const status = providerError?.status ?? 500;
      logEvent("send_media_failed", {
        status,
        error_type: error instanceof Error ? error.name : typeof error,
      });
      fail("manual_media_failed", failureReason(error, "send_exception"), {
        status,
        context: { category: providerError?.category ?? null },
      });
      return { status };
    },
  });
});
