import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import { ProviderError } from "../_shared/whatsappProvider.ts";
import { deliverTextMessage } from "../_shared/messageDelivery.ts";
import {
  corsHeaders as buildCorsHeaders,
  createServiceClient,
  createUserClient,
  getDeviceCredentials,
  handlePreflight,
  requireUser,
} from "../_shared/request-security.ts";
import { failureLogger, failureReason } from "../_shared/failure-log.ts";

const fail = failureLogger("send-message");

serve(async (req) => {
  const corsHeaders = buildCorsHeaders(req);
  const preflight = handlePreflight(req);
  if (preflight) return preflight;
  try {
    const { conversation_id, text, idempotency_key } = await req.json();
    if (
      !conversation_id ||
      !String(text ?? "").trim() ||
      typeof idempotency_key !== "string" ||
      !/^[a-zA-Z0-9:_-]{16,160}$/.test(idempotency_key)
    ) {
      fail("manual_send_refused", "required_fields_missing", { status: 400 });
      return Response.json(
        { error: "conversation_id, text and idempotency_key required" },
        { status: 400, headers: corsHeaders },
      );
    }
    await requireUser(req);
    const userClient = createUserClient(req);
    const { data: humanControlAllowed, error: humanControlError } = await userClient.rpc(
      "eva_conversation_human_send_allowed",
      { p_conversation_id: conversation_id },
    );
    if (humanControlError || humanControlAllowed !== true) {
      fail(
        "manual_send_refused",
        humanControlError
          ? `human_control_error_${failureReason(humanControlError, "rpc")}`
          : "human_control_not_allowed",
        { status: 403 },
      );
      return Response.json(
        { error: "Atendimento humano autorizado é obrigatório para enviar mensagens." },
        { status: 403, headers: corsHeaders },
      );
    }
    const supabase = createServiceClient();
    const { data: conversation, error: conversationError } = await supabase
      .from("conversations")
      .select("id, contact_number, device_id, devices(id, provider, instance_name)")
      .eq("id", conversation_id)
      .single();
    const device = Array.isArray(conversation?.devices)
      ? conversation.devices[0]
      : conversation?.devices;
    if (!conversation || !device) {
      fail(
        "manual_send_refused",
        conversationError
          ? `conversation_error_${failureReason(conversationError, "rpc")}`
          : !conversation
            ? "conversation_not_found"
            : "device_not_linked",
        { status: 404 },
      );
      return Response.json(
        { error: "Conversation or device not found" },
        { status: 404, headers: corsHeaders },
      );
    }
    const credentials = await getDeviceCredentials(supabase, device.id);
    const result = await deliverTextMessage(
      {
        service: supabase,
        device: { ...device, ...credentials },
        conversationId: conversation.id,
        source: "manual",
        idempotencyKey: `manual:${idempotency_key}`,
      },
      conversation.contact_number,
      String(text).trim(),
    );
    return Response.json(
      { ok: true, provider_message_id: result.messageId ?? null },
      { headers: corsHeaders },
    );
  } catch (error) {
    const providerError = error instanceof ProviderError ? error : null;
    fail("manual_send_failed", failureReason(error, "send_exception"), {
      status: providerError?.status ?? 500,
    });
    return Response.json(
      { error: "Não foi possível enviar a mensagem." },
      { status: providerError?.status ?? 500, headers: corsHeaders },
    );
  }
});
