import { useEffect, useRef, useState } from "react";
import { useNavigate } from "react-router-dom";
import { supabase } from "@/integrations/supabase/client";
import { evaRpc } from "@/integrations/supabase/rpc";
import { Button } from "@/components/ui/button";
import { Badge } from "@/components/ui/badge";
import { Textarea } from "@/components/ui/textarea";
import { toast } from "sonner";
import { Bot, ExternalLink, Pause, Play, Send, Loader2, RefreshCw } from "lucide-react";
import type { ChatMessage } from "../types";
import {
  describeConversationControlError,
  describeRpcError,
  describeSendMessageError,
} from "@/lib/eva/conversation-errors";

type ConvState = {
  agent_paused: boolean;
  paused_by: string | null;
  status: string | null;
};

type Props = {
  leadId: string;
  conversationId: string | null;
  onReconciled: () => void;
};

type ReconciliationContext = {
  currentConversationId: string | null;
  candidateConversationId: string | null;
  candidateCount: number;
  eligible: boolean;
};

export function ConversationTab({ leadId, conversationId, onReconciled }: Props) {
  const navigate = useNavigate();
  const [messages, setMessages] = useState<ChatMessage[]>([]);
  const [conv, setConv] = useState<ConvState | null>(null);
  const [input, setInput] = useState("");
  const [sending, setSending] = useState(false);
  const [reconciling, setReconciling] = useState(false);
  const [loading, setLoading] = useState(true);
  const scrollRef = useRef<HTMLDivElement | null>(null);
  const pendingSendRef = useRef<{ conversationId: string; text: string; key: string } | null>(null);

  useEffect(() => {
    if (!conversationId) {
      setLoading(false);
      return;
    }
    setLoading(true);
    setMessages([]);
    setConv(null);

    let active = true;
    (async () => {
      const [{ data: msgs, error: mErr }, { data: c, error: cErr }] = await Promise.all([
        supabase
          .from("messages")
          .select("id, role, content, created_at")
          .eq("conversation_id", conversationId)
          .order("created_at"),
        supabase
          .from("conversations")
          .select("agent_paused, paused_by, status")
          .eq("id", conversationId)
          .maybeSingle(),
      ]);
      if (!active) return;
      if (mErr) toast.error("Falha ao carregar mensagens");
      if (cErr) toast.error("Falha ao carregar conversa");
      setMessages((msgs as ChatMessage[]) ?? []);
      setConv((c as ConvState) ?? null);
      setLoading(false);
    })();

    const channel = supabase
      .channel(`lead-conv-${conversationId}`)
      .on(
        "postgres_changes",
        {
          event: "INSERT",
          schema: "public",
          table: "messages",
          filter: `conversation_id=eq.${conversationId}`,
        },
        (payload) => {
          setMessages((prev) => {
            const row = payload.new as ChatMessage;
            if (prev.some((m) => m.id === row.id)) return prev;
            return [...prev, row];
          });
        },
      )
      .on(
        "postgres_changes",
        {
          event: "UPDATE",
          schema: "public",
          table: "conversations",
          filter: `id=eq.${conversationId}`,
        },
        (payload) => {
          const row = payload.new as ConvState;
          setConv({ agent_paused: row.agent_paused, paused_by: row.paused_by, status: row.status });
        },
      )
      .subscribe();

    return () => {
      active = false;
      supabase.removeChannel(channel);
    };
  }, [conversationId]);

  useEffect(() => {
    scrollRef.current?.scrollTo({ top: scrollRef.current.scrollHeight, behavior: "smooth" });
  }, [messages.length]);

  const togglePause = async () => {
    if (!conversationId || !conv) return;
    const takingOver = !conv.agent_paused;
    const returnEvidence = takingOver
      ? null
      : {
          summary: window.prompt("Resumo do atendimento humano")?.trim(),
          outcome: window.prompt("Resultado do atendimento")?.trim(),
          nextAction: window.prompt("Próxima ação da EVA")?.trim(),
          expectation: window.prompt("Expectativa do cliente (opcional)")?.trim() ?? "",
        };

    if (
      !takingOver &&
      (!returnEvidence?.summary || !returnEvidence.outcome || !returnEvidence.nextAction)
    ) {
      toast.error("Para retomar a EVA, informe resumo, resultado e próxima ação.");
      return;
    }

    const { error } = takingOver
      ? await supabase.rpc("eva_conversation_takeover", {
          p_conversation_id: conversationId,
          p_reason_code: "CONVERSATION_TAKEOVER",
          p_note: "Atendimento humano iniciado pela interface.",
          p_idempotency_key: crypto.randomUUID(),
        })
      : await supabase.rpc("eva_conversation_return_to_ai", {
          p_conversation_id: conversationId,
          p_summary: returnEvidence!.summary!,
          p_outcome_code: returnEvidence!.outcome!,
          p_next_action: returnEvidence!.nextAction!,
          p_customer_expectation: returnEvidence!.expectation,
          p_idempotency_key: crypto.randomUUID(),
        });
    if (error) {
      toast.error(describeConversationControlError(error, takingOver ? "takeover" : "return"));
      return;
    }
    setConv({ ...conv, agent_paused: takingOver, paused_by: takingOver ? "human" : "none" });
    toast.success(takingOver ? "IA pausada" : "IA retomada");
    if (takingOver) {
      supabase.functions
        .invoke("transfer-on-pause", { body: { conversation_id: conversationId } })
        .catch(() => {});
    }
  };

  const send = async () => {
    if (!input.trim() || !conversationId || sending) return;
    const text = input.trim();
    // Retrying the same text after a failure or timeout reuses the key, so the customer never
    // gets the message twice; a different text starts a new send.
    const pending = pendingSendRef.current;
    const idempotencyKey =
      pending && pending.conversationId === conversationId && pending.text === text
        ? pending.key
        : crypto.randomUUID();
    pendingSendRef.current = { conversationId, text, key: idempotencyKey };
    setSending(true);
    const { error } = await supabase.functions.invoke("send-message", {
      body: {
        conversation_id: conversationId,
        text,
        idempotency_key: idempotencyKey,
      },
    });
    setSending(false);
    if (error) {
      toast.error(await describeSendMessageError(error));
      return;
    }
    pendingSendRef.current = null;
    setInput("");
  };

  const reconcileConversation = async () => {
    if (!conversationId || reconciling) return;
    setReconciling(true);
    const { data: contextData, error: contextError } = await evaRpc(
      "eva_crm_lead_conversation_reconciliation_context",
      { p_lead_id: leadId },
    );
    if (contextError) {
      setReconciling(false);
      toast.error(
        describeRpcError(contextError, "Não foi possível conferir as conversas deste lead."),
      );
      return;
    }
    const context = contextData as ReconciliationContext;
    if (
      !context.eligible ||
      context.currentConversationId !== conversationId ||
      !context.candidateConversationId ||
      context.candidateCount !== 1
    ) {
      setReconciling(false);
      toast.error("Não há uma única conversa ativa compatível para reconciliar.");
      return;
    }
    if (!window.confirm("Vincular este lead à única conversa ativa do mesmo telefone?")) {
      setReconciling(false);
      return;
    }
    const { data, error } = await evaRpc("eva_crm_relink_lead_conversation", {
      p_lead_id: leadId,
      p_expected_conversation_id: conversationId,
      p_target_conversation_id: context.candidateConversationId,
      p_reason: "Conversa do lead encerrada; reconciliação com a única conversa ativa do telefone.",
      p_idempotency_key: crypto.randomUUID(),
    });
    setReconciling(false);
    if (error) {
      toast.error(describeRpcError(error, "Não foi possível vincular o lead à conversa ativa."));
      return;
    }
    const reconciled = data as { conversationId?: string };
    if (!reconciled.conversationId) {
      toast.error("A reconciliação não retornou a conversa ativa.");
      return;
    }
    toast.success("Lead vinculado à conversa ativa.");
    onReconciled();
    navigate(`/inbox/${reconciled.conversationId}`);
  };

  if (!conversationId) {
    return (
      <div className="rounded-md border border-dashed p-8 text-center text-sm text-muted-foreground">
        Este lead ainda não está vinculado a uma conversa. Quando o lead responder no WhatsApp, a
        conversa aparecerá aqui.
      </div>
    );
  }

  const paused = conv?.agent_paused ?? false;
  const pausedBy = conv?.paused_by ?? "none";

  return (
    <div className="flex h-[60vh] flex-col overflow-hidden rounded-lg border">
      {/* Header */}
      <div className="flex flex-wrap items-center justify-between gap-2 border-b bg-muted/40 px-3 py-2">
        <div className="flex items-center gap-2">
          <Bot className="h-4 w-4 text-primary" />
          {paused ? (
            <Badge variant="secondary" className="bg-warning/20 text-warning">
              IA pausada
              {pausedBy && pausedBy !== "none"
                ? ` (${pausedBy === "human" ? "humano" : pausedBy})`
                : ""}
            </Badge>
          ) : (
            <Badge variant="secondary" className="bg-primary/20 text-primary">
              IA ativa
            </Badge>
          )}
        </div>
        <div className="flex items-center gap-2">
          {conv?.status === "closed" && (
            <Button
              size="sm"
              variant="outline"
              onClick={reconcileConversation}
              disabled={reconciling}
            >
              {reconciling ? (
                <Loader2 className="mr-1 h-3 w-3 animate-spin" />
              ) : (
                <RefreshCw className="mr-1 h-3 w-3" />
              )}
              Reconciliar conversa ativa
            </Button>
          )}
          <Button size="sm" variant={paused ? "default" : "outline"} onClick={togglePause}>
            {paused ? (
              <>
                <Play className="mr-1 h-3 w-3" />
                Retomar IA
              </>
            ) : (
              <>
                <Pause className="mr-1 h-3 w-3" />
                Pausar IA
              </>
            )}
          </Button>
          <Button size="sm" variant="ghost" onClick={() => navigate(`/inbox/${conversationId}`)}>
            <ExternalLink className="mr-1 h-3 w-3" />
            Inbox
          </Button>
        </div>
      </div>

      {/* Messages */}
      <div ref={scrollRef} className="flex-1 space-y-2 overflow-y-auto bg-background p-3">
        {loading ? (
          <div className="flex h-full items-center justify-center text-sm text-muted-foreground">
            <Loader2 className="mr-2 h-4 w-4 animate-spin" />
            Carregando…
          </div>
        ) : messages.length === 0 ? (
          <div className="flex h-full items-center justify-center text-sm text-muted-foreground">
            Nenhuma mensagem ainda.
          </div>
        ) : (
          messages.map((m) => (
            <div
              key={m.id}
              className={`flex ${m.role === "assistant" ? "justify-end" : "justify-start"}`}
            >
              <div
                className={`max-w-[80%] rounded-2xl px-3 py-2 text-sm ${
                  m.role === "assistant"
                    ? "bg-primary text-primary-foreground rounded-br-sm"
                    : "border bg-card rounded-bl-sm"
                }`}
              >
                <p className="whitespace-pre-wrap break-words">{m.content || "Mídia"}</p>
                <p
                  className={`mt-1 text-[10px] ${m.role === "assistant" ? "text-primary-foreground/70" : "text-muted-foreground"}`}
                >
                  {m.role === "assistant" ? "IA / Vendedor" : "Lead"} ·{" "}
                  {new Date(m.created_at).toLocaleString("pt-BR", {
                    day: "2-digit",
                    month: "2-digit",
                    hour: "2-digit",
                    minute: "2-digit",
                  })}
                </p>
              </div>
            </div>
          ))
        )}
      </div>

      {/* Composer */}
      <div className="border-t bg-muted/40 p-2">
        <div className="flex items-end gap-2">
          <Textarea
            value={input}
            onChange={(e) => setInput(e.target.value)}
            onKeyDown={(e) => {
              if (e.key === "Enter" && !e.shiftKey) {
                e.preventDefault();
                send();
              }
            }}
            placeholder={paused ? "Escreva como vendedor…" : "Escreva (a IA continua ativa)…"}
            rows={2}
            className="min-h-[44px] resize-none bg-background"
          />
          <Button
            onClick={send}
            disabled={!input.trim() || sending}
            size="icon"
            className="h-11 w-11 shrink-0"
          >
            {sending ? <Loader2 className="h-4 w-4 animate-spin" /> : <Send className="h-4 w-4" />}
          </Button>
        </div>
        {!paused && (
          <p className="mt-1 text-[11px] text-muted-foreground">
            Dica: pause a IA se você quiser assumir a conversa manualmente.
          </p>
        )}
      </div>
    </div>
  );
}
