import { useCallback, useState } from "react";
import { toast } from "sonner";
import { supabase } from "@/integrations/supabase/client";
import { describeSendMessageError } from "@/lib/eva/conversation-errors";
import {
  clearPendingManualSend,
  hashManualSendContent,
  persistPendingManualSend,
  readPendingManualSend,
  resolveManualSendAttempt,
} from "./manual-send";

/**
 * Envio manual pela edge `send-message`. A chave de idempotência fica no sessionStorage até o
 * envio ser resolvido: clique repetido ou timeout reaproveita o mesmo recibo, e um texto novo
 * fica bloqueado enquanto existir uma tentativa pendente (mesma regra do Inbox).
 */
export function useManualSend(conversationId: string | undefined) {
  const [input, setInput] = useState("");
  const [sending, setSending] = useState(false);

  const send = useCallback(async () => {
    const text = input.trim();
    if (!text || !conversationId || sending) return;
    const contentHash = await hashManualSendContent(text);
    const pending = readPendingManualSend(conversationId);
    const attempt = resolveManualSendAttempt(pending, contentHash, () => crypto.randomUUID());
    if (attempt.blocked || !attempt.idempotencyKey) {
      toast.error(
        "Existe um envio pendente nesta conversa. Reenvie o mesmo texto ou aguarde a resolução.",
      );
      return;
    }
    const idempotencyKey = attempt.idempotencyKey;
    persistPendingManualSend(conversationId, { idempotencyKey, contentHash });

    setSending(true);
    const { data, error } = await supabase.functions.invoke("send-message", {
      body: { conversation_id: conversationId, text, idempotency_key: idempotencyKey },
    });
    setSending(false);

    if (error) {
      toast.error(await describeSendMessageError(error));
      return;
    }

    if ((data as { outcome?: string } | null)?.outcome === "delivery_unknown") {
      toast.error("O envio está sem confirmação. Reenvie o mesmo texto para consultar o recibo.");
      return;
    }

    setInput("");
    clearPendingManualSend(conversationId);
  }, [conversationId, input, sending]);

  return { input, setInput, sending, send };
}
