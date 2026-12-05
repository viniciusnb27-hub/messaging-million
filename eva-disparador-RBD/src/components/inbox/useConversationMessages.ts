import { useCallback, useEffect, useRef, useState } from "react";
import type { RealtimePostgresChangesPayload } from "@supabase/supabase-js";
import { toast } from "sonner";
import { supabase } from "@/integrations/supabase/client";
import type { Message } from "./types";

const MESSAGE_PAGE_SIZE = 50;
const MESSAGE_COLUMNS =
  "id, conversation_id, role, content, media_url, media_type, created_at, source_device_id";

/**
 * Linha do tempo da conversa: leitura paginada (a conversa e as conversas antigas mescladas nela),
 * mensagens novas por realtime e controle de rolagem. Sob RLS: só devolve o que o usuário pode ver.
 */
export function useConversationMessages(conversationId: string | undefined) {
  const [messages, setMessages] = useState<Message[]>([]);
  const [loading, setLoading] = useState(false);
  const [loadingOlder, setLoadingOlder] = useState(false);
  const [hasOlder, setHasOlder] = useState(false);
  const viewportRef = useRef<HTMLDivElement>(null);
  const threadIdsRef = useRef<string[]>([]);
  const shouldStickToBottomRef = useRef(true);
  const pendingScrollRestoreRef = useRef<{ height: number; top: number } | null>(null);

  useEffect(() => {
    if (!conversationId) {
      setMessages([]);
      setHasOlder(false);
      return;
    }

    let cancelled = false;
    shouldStickToBottomRef.current = true;
    setMessages([]);
    setLoading(true);
    setHasOlder(false);

    const loadMessages = async () => {
      // Conversa por cliente: a conversa e as conversas antigas mescladas nela formam uma
      // linha do tempo só. Sem conversa mesclada (ou sem a coluna) lê só esta conversa.
      const { data: mergedRows, error: mergedError } = await supabase
        .from("conversations")
        .select("id")
        .filter("merged_into_conversation_id", "eq", conversationId)
        .limit(50);
      const threadIds = [
        conversationId,
        ...(mergedError ? [] : ((mergedRows ?? []) as Array<{ id: string }>).map((row) => row.id)),
      ];
      if (cancelled) return;
      threadIdsRef.current = threadIds;
      const { data, error } = await supabase
        .from("messages")
        .select(MESSAGE_COLUMNS)
        .in("conversation_id", threadIds)
        .order("created_at", { ascending: false })
        .limit(MESSAGE_PAGE_SIZE);

      if (cancelled) return;

      if (error) {
        toast.error("Não foi possível carregar as mensagens desta conversa.");
        setLoading(false);
        return;
      }

      const fetchedMessages = ((data ?? []) as unknown as Message[]).reverse();
      setMessages(fetchedMessages);
      setHasOlder(fetchedMessages.length === MESSAGE_PAGE_SIZE);
      setLoading(false);
    };

    void loadMessages();

    const channel = supabase
      .channel(`inbox-messages-${conversationId}`)
      .on(
        "postgres_changes",
        {
          event: "INSERT",
          schema: "public",
          table: "messages",
          filter: `conversation_id=eq.${conversationId}`,
        },
        (payload: RealtimePostgresChangesPayload<Record<string, unknown>>) => {
          const viewport = viewportRef.current;
          if (viewport) {
            const distanceFromBottom =
              viewport.scrollHeight - viewport.scrollTop - viewport.clientHeight;
            shouldStickToBottomRef.current = distanceFromBottom < 120;
          }

          const incomingMessage = payload.new as unknown as Message;
          setMessages((currentMessages) =>
            currentMessages.some((message) => message.id === incomingMessage.id)
              ? currentMessages
              : [...currentMessages, incomingMessage],
          );
        },
      )
      .subscribe();

    return () => {
      cancelled = true;
      void supabase.removeChannel(channel);
    };
  }, [conversationId]);

  useEffect(() => {
    const viewport = viewportRef.current;
    if (!viewport) return;

    const restorePosition = pendingScrollRestoreRef.current;
    if (restorePosition) {
      viewport.scrollTop = viewport.scrollHeight - restorePosition.height + restorePosition.top;
      pendingScrollRestoreRef.current = null;
      return;
    }

    if (shouldStickToBottomRef.current) {
      viewport.scrollTop = viewport.scrollHeight;
    }
  }, [messages]);

  const loadOlder = useCallback(async () => {
    const firstMessage = messages[0];
    if (!conversationId || !firstMessage || !hasOlder || loadingOlder) return;

    const viewport = viewportRef.current;
    if (viewport) {
      pendingScrollRestoreRef.current = {
        height: viewport.scrollHeight,
        top: viewport.scrollTop,
      };
    }

    setLoadingOlder(true);
    const { data, error } = await supabase
      .from("messages")
      .select(MESSAGE_COLUMNS)
      .in(
        "conversation_id",
        threadIdsRef.current.length > 0 ? threadIdsRef.current : [conversationId],
      )
      .lt("created_at", firstMessage.created_at)
      .order("created_at", { ascending: false })
      .limit(MESSAGE_PAGE_SIZE);

    if (error) {
      pendingScrollRestoreRef.current = null;
      toast.error("Não foi possível carregar mensagens anteriores.");
      setLoadingOlder(false);
      return;
    }

    const olderMessages = ((data ?? []) as unknown as Message[]).reverse();
    setMessages((currentMessages) => {
      const knownIds = new Set(currentMessages.map((message) => message.id));
      return [...olderMessages.filter((message) => !knownIds.has(message.id)), ...currentMessages];
    });
    setHasOlder(olderMessages.length === MESSAGE_PAGE_SIZE);
    setLoadingOlder(false);
  }, [conversationId, hasOlder, loadingOlder, messages]);

  return { messages, loading, loadingOlder, hasOlder, viewportRef, loadOlder };
}
