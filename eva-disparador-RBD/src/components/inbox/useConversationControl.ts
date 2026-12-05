import { useCallback, useState } from "react";
import { toast } from "sonner";
import { supabase } from "@/integrations/supabase/client";
import { describeConversationControlError } from "@/lib/eva/conversation-errors";
import type { Conversation } from "./types";

export type ReturnEvidence = {
  summary: string;
  outcome: string;
  nextAction: string;
  expectation: string;
};

/**
 * Assumir e devolver à IA, sempre pelas RPCs governadas (a tela nunca grava `agent_paused`).
 * `onChange` recebe a conversa já com o novo estado, para quem a guarda atualizar a lista.
 */
export function useConversationControl(
  conversation: Conversation | null,
  onChange: (next: Conversation) => void,
) {
  const [busy, setBusy] = useState(false);

  const takeOver = useCallback(async (): Promise<boolean> => {
    if (!conversation || busy) return false;
    setBusy(true);
    const { error } = await supabase.rpc("eva_conversation_takeover", {
      p_conversation_id: conversation.id,
      p_reason_code: "CONVERSATION_TAKEOVER",
      p_note: "Atendimento humano iniciado pela inbox.",
      p_idempotency_key: crypto.randomUUID(),
    });
    setBusy(false);
    if (error) {
      toast.error(describeConversationControlError(error, "takeover"));
      return false;
    }
    onChange({ ...conversation, agent_paused: true });
    toast.success("Agente pausado");
    void supabase.functions
      .invoke("transfer-on-pause", { body: { conversation_id: conversation.id } })
      .then(({ error: transferError }) => {
        if (transferError)
          toast.error("A conversa foi pausada, mas a transferência não foi concluída.");
      });
    return true;
  }, [busy, conversation, onChange]);

  const returnToAi = useCallback(
    async (evidence: ReturnEvidence): Promise<boolean> => {
      if (!conversation || busy) return false;
      if (!evidence.summary || !evidence.outcome || !evidence.nextAction) {
        toast.error("Para retomar a EVA, informe resumo, resultado e próxima ação.");
        return false;
      }
      setBusy(true);
      const { error } = await supabase.rpc("eva_conversation_return_to_ai", {
        p_conversation_id: conversation.id,
        p_summary: evidence.summary,
        p_outcome_code: evidence.outcome,
        p_next_action: evidence.nextAction,
        p_customer_expectation: evidence.expectation,
        p_idempotency_key: crypto.randomUUID(),
      });
      setBusy(false);
      if (error) {
        toast.error(describeConversationControlError(error, "return"));
        return false;
      }
      onChange({ ...conversation, agent_paused: false });
      toast.success("Agente retomado");
      return true;
    },
    [busy, conversation, onChange],
  );

  return { busy, takeOver, returnToAi };
}
