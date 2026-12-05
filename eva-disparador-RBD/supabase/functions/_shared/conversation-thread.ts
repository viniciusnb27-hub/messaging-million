// Conversa por cliente (eva_conversa_por_cliente_20261021): a conversa raiz do cliente e as
// conversas antigas mescladas nela formam uma linha do tempo só. Nada é movido no banco; quem
// lê o histórico (agente, Inbox) junta a raiz com as mescladas.

type SupabaseLike = any;

/** Limite de conversas mescladas lidas junto com a raiz. */
export const MAX_MERGED_CONVERSATIONS = 50;

/**
 * Ids da linha do tempo do cliente: a raiz primeiro e depois as conversas mescladas nela.
 * Com a flag desligada não existe conversa mesclada e o resultado é só a raiz. Se a coluna
 * ainda não existe (migration não aplicada) ou a leitura falha, também devolve só a raiz:
 * o histórico nunca fica menor do que era antes.
 */
export async function loadConversationThreadIds(
  supabase: SupabaseLike,
  conversationId: string,
): Promise<string[]> {
  try {
    const { data, error } = await supabase
      .from("conversations")
      .select("id")
      .eq("merged_into_conversation_id", conversationId)
      .order("created_at", { ascending: true })
      .limit(MAX_MERGED_CONVERSATIONS);
    if (error || !Array.isArray(data)) return [conversationId];
    const merged = data
      .map((row: { id?: unknown }) => row?.id)
      .filter((id: unknown): id is string => typeof id === "string" && id !== conversationId);
    return [conversationId, ...merged];
  } catch {
    return [conversationId];
  }
}
