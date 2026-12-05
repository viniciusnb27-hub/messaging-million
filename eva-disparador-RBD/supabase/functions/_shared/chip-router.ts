// Roteador de chips da EVA (eva_roteador_de_chips_20261021). Com a flag da empresa ligada, a
// resposta sai do chip da conversa enquanto ele está saudável e com cota; se ele cai, o banco
// passa a conversa para o próximo chip saudável do grupo e devolve a mensagem de continuidade.
// Com a flag desligada, ou sem a migration, nada muda: o chip continua o mesmo.

type SupabaseLike = any;

export type ReplyChipRoute = {
  routerEnabled: boolean;
  deviceId: string | null;
  switched: boolean;
  reason: string;
  continuityMessage: string | null;
};

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/**
 * Pergunta ao banco por qual chip a resposta deve sair. Falha de leitura (RPC ausente antes da
 * migration, erro de rede) nunca troca o chip: devolve null e a process-message segue como hoje.
 */
export async function routeReplyChip(
  supabase: SupabaseLike,
  input: { conversationId: string; currentDeviceId: string; currentFailed: boolean },
): Promise<ReplyChipRoute | null> {
  try {
    const { data, error } = await supabase.rpc("eva_chip_router_reply_device", {
      p_conversation_id: input.conversationId,
      p_current_device_id: input.currentDeviceId,
      p_current_failed: input.currentFailed,
    });
    if (error || !data || typeof data !== "object") return null;
    const row = data as Record<string, unknown>;
    const deviceId =
      typeof row.deviceId === "string" && UUID.test(row.deviceId) ? row.deviceId : null;
    const continuity =
      typeof row.continuityMessage === "string" && row.continuityMessage.trim().length > 0
        ? row.continuityMessage.trim()
        : null;
    return {
      routerEnabled: row.routerEnabled === true,
      deviceId,
      switched: row.switched === true && deviceId !== null && deviceId !== input.currentDeviceId,
      reason: typeof row.reason === "string" ? row.reason : "unknown",
      continuityMessage: continuity,
    };
  } catch {
    return null;
  }
}

/**
 * Chave da mensagem de continuidade. Fica fora do prefixo agent:<job>: para que uma nova
 * tentativa do job ainda gere a resposta se só a continuidade tiver saído.
 */
export function chipContinuityIdempotencyKey(input: {
  jobId: string | null;
  conversationId: string;
  deviceId: string;
}): string {
  return input.jobId
    ? `chip-switch:${input.jobId}:${input.deviceId}`
    : `chip-switch:${input.conversationId}:${input.deviceId}`;
}
