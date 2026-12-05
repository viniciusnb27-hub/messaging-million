// Lógica do envio manual de mídia, sem imports de runtime: index.ts injeta as dependências e
// os testes injetam mocks. A conversa define número e chip (nunca o corpo), o atendimento
// humano precisa estar autorizado e a entrega passa pelo outbox com idempotência.
export const SEND_MEDIA_TYPES = new Set(["image", "video", "audio", "document"]);

type RpcResult = { data: unknown; error: unknown };
type ConversationRow = {
  id: string;
  contact_number: string;
  device_id: string | null;
  devices: unknown;
};

export type SendMediaDeps = {
  corsHeaders: HeadersInit;
  requireUser: (req: Request) => Promise<unknown>;
  humanSendAllowed: (req: Request, conversationId: string) => Promise<RpcResult>;
  loadConversation: (
    conversationId: string,
  ) => Promise<{ data: ConversationRow | null; error: unknown }>;
  getDeviceCredentials: (deviceId: string) => Promise<Record<string, unknown>>;
  deliverMedia: (input: {
    device: Record<string, unknown> & { id: string };
    conversationId: string;
    idempotencyKey: string;
    number: string;
    mediaUrl: string;
    mediaType: string;
    caption: string;
  }) => Promise<{ messageId?: string | null } | null | undefined>;
  fail: (event: string, reason: string, details: Record<string, unknown>) => void;
  failureReason: (error: unknown, fallback: string) => string;
  onError: (error: unknown) => { status: number };
};

export async function handleSendMedia(req: Request, deps: SendMediaDeps): Promise<Response> {
  const headers = deps.corsHeaders;
  try {
    const { conversation_id, media_url, media_type, caption, idempotency_key } = await req.json();
    const mediaType = String(media_type || "image");
    if (
      !conversation_id ||
      typeof media_url !== "string" ||
      !/^https:\/\//i.test(media_url.trim()) ||
      !SEND_MEDIA_TYPES.has(mediaType) ||
      typeof idempotency_key !== "string" ||
      !/^[a-zA-Z0-9:_-]{16,160}$/.test(idempotency_key)
    ) {
      deps.fail("manual_media_refused", "required_fields_missing", { status: 400 });
      return Response.json(
        { error: "conversation_id, media_url (https) and idempotency_key required" },
        { status: 400, headers },
      );
    }
    await deps.requireUser(req);
    const { data: allowed, error: allowedError } = await deps.humanSendAllowed(
      req,
      String(conversation_id),
    );
    if (allowedError || allowed !== true) {
      deps.fail(
        "manual_media_refused",
        allowedError
          ? `human_control_error_${deps.failureReason(allowedError, "rpc")}`
          : "human_control_not_allowed",
        { status: 403 },
      );
      return Response.json(
        { error: "Atendimento humano autorizado é obrigatório para enviar mídia." },
        { status: 403, headers },
      );
    }
    const { data: conversation, error: conversationError } = await deps.loadConversation(
      String(conversation_id),
    );
    const device = (
      Array.isArray(conversation?.devices) ? conversation.devices[0] : conversation?.devices
    ) as (Record<string, unknown> & { id: string }) | null | undefined;
    if (!conversation || !device) {
      deps.fail(
        "manual_media_refused",
        conversationError
          ? `conversation_error_${deps.failureReason(conversationError, "rpc")}`
          : !conversation
            ? "conversation_not_found"
            : "device_not_linked",
        { status: 404 },
      );
      return Response.json({ error: "Conversation or device not found" }, { status: 404, headers });
    }
    const credentials = await deps.getDeviceCredentials(device.id);
    const result = await deps.deliverMedia({
      device: { ...device, ...credentials },
      conversationId: conversation.id,
      idempotencyKey: `manual-media:${idempotency_key}`,
      number: conversation.contact_number,
      mediaUrl: media_url.trim(),
      mediaType,
      caption: String(caption ?? ""),
    });
    return Response.json({ ok: true, provider_message_id: result?.messageId ?? null }, { headers });
  } catch (error) {
    const { status } = deps.onError(error);
    return Response.json({ error: "Não foi possível enviar a mídia." }, { status, headers });
  }
}
