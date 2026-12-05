import { useEffect, useId, useImperativeHandle, useMemo, useRef, useState } from "react";
import type { ReactNode, Ref } from "react";
import {
  ChevronLeft,
  Download,
  Image as ImageIcon,
  MessageSquare,
  MicOff,
  Pause,
  Play,
  Send,
  Smartphone,
} from "lucide-react";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Dialog, DialogContent, DialogTitle } from "@/components/ui/dialog";
import { Skeleton } from "@/components/ui/skeleton";
import { Textarea } from "@/components/ui/textarea";
import { ConversationSaleBar } from "@/components/crm/ConversationSaleBar";
import { QuickReplyPopover, useQuickReplySlash } from "@/components/eva/vender/QuickReplyPopover";
import { supabase } from "@/integrations/supabase/client";
import {
  describeMessageChip,
  formatMessageTime,
  groupMessagesByDay,
  threadUsesSeveralChips,
} from "@/lib/inboxPresentation";
import type { QuickReply } from "@/lib/eva/seller-tools-client";
import {
  displayPhone,
  getConversationStateLabel,
  type AgentMessageJob,
  type Conversation,
  type Device,
  type Message,
} from "./types";
import { useConversationControl, type ReturnEvidence } from "./useConversationControl";
import { useConversationMessages } from "./useConversationMessages";
import { useManualSend } from "./useManualSend";

export type ConversationPaneHandle = {
  /** Põe o texto no fim do campo de mensagem (só quando o vendedor está no controle). */
  insertText: (text: string) => void;
  focus: () => void;
};

export type ConversationPaneProps = {
  conversation: Conversation;
  /** Recebe a conversa já com o novo estado depois de assumir ou devolver à IA. */
  onConversationChange: (next: Conversation) => void;
  devices?: readonly Device[];
  /** Última falha da automação nesta conversa (o Inbox lê da lista). */
  failedJob?: AgentMessageJob | null;
  onRetryJob?: (jobId: string) => void;
  /** Botão "voltar" do celular (Inbox: volta para a lista). */
  onBack?: () => void;
  /** Barra de venda do Inbox. O cockpit tem a aba Venda e não usa. */
  showSaleBar?: boolean;
  /** Inbox: mostra agente, aparelho e estado abaixo do cabeçalho. */
  showMeta?: boolean;
  /**
   * Quando existe, "Retomar" pede a devolução por este formulário em vez dos `window.prompt`
   * do Inbox. O cockpit passa o seu `ReturnToAiForm`.
   */
  onRequestReturn?: () => void;
  /** Cockpit: sem cabeçalho (nome e botões ficam na barra de ação do cockpit). */
  hideHeader?: boolean;
  /** Faixa fixa no topo da conversa (resumo da IA). */
  topSlot?: ReactNode;
  /** Respostas rápidas: "/" no campo abre a lista e insere o texto. */
  quickReplies?: readonly QuickReply[];
  /** Consulta `eva_conversation_human_send_allowed` antes de liberar o campo. */
  checkSendPermission?: boolean;
  ref?: Ref<ConversationPaneHandle>;
};

type SendPermission = "unknown" | "allowed" | "denied";

/** Pergunta ao banco se o usuário pode responder. Falha de rede não bloqueia: a edge decide. */
function useHumanSendPermission(conversationId: string, paused: boolean, enabled: boolean) {
  const [state, setState] = useState<SendPermission>("unknown");
  useEffect(() => {
    if (!enabled || !paused) {
      setState("unknown");
      return;
    }
    let cancelled = false;
    void supabase
      .rpc("eva_conversation_human_send_allowed", { p_conversation_id: conversationId })
      .then(({ data, error }) => {
        if (cancelled) return;
        setState(error ? "unknown" : data === true ? "allowed" : "denied");
      });
    return () => {
      cancelled = true;
    };
  }, [conversationId, enabled, paused]);
  return state;
}

/** Legado do Inbox: quatro perguntas seguidas. Só roda quando ninguém passou `onRequestReturn`. */
function promptReturnEvidence(): ReturnEvidence {
  return {
    summary: window.prompt("Resumo do atendimento humano")?.trim() ?? "",
    outcome: window.prompt("Resultado do atendimento")?.trim() ?? "",
    nextAction: window.prompt("Próxima ação da EVA")?.trim() ?? "",
    expectation: window.prompt("Expectativa do cliente (opcional)")?.trim() ?? "",
  };
}

/**
 * Núcleo da conversa, extraído do Inbox: cabeçalho com assumir/retomar, mensagens com mídia,
 * envio manual idempotente e composer. O Inbox e o cockpit do vendedor usam este componente.
 */
export function ConversationPane({
  conversation,
  onConversationChange,
  devices = [],
  failedJob = null,
  onRetryJob,
  onBack,
  showSaleBar = false,
  showMeta = false,
  onRequestReturn,
  topSlot,
  hideHeader = false,
  quickReplies,
  checkSendPermission = false,
  ref,
}: ConversationPaneProps) {
  const { messages, loading, loadingOlder, hasOlder, viewportRef, loadOlder } =
    useConversationMessages(conversation.id);
  const { input, setInput, sending, send } = useManualSend(conversation.id);
  const control = useConversationControl(conversation, onConversationChange);
  const permission = useHumanSendPermission(
    conversation.id,
    conversation.agent_paused,
    checkSendPermission,
  );
  const [lightboxUrl, setLightboxUrl] = useState<string | null>(null);
  const textareaRef = useRef<HTMLTextAreaElement>(null);
  const listboxId = useId();

  const slash = useQuickReplySlash({
    text: input,
    onTextChange: setInput,
    replies: quickReplies ?? [],
    onPicked: () => textareaRef.current?.focus(),
  });

  useImperativeHandle(
    ref,
    () => ({
      insertText: (text) => {
        setInput((current) =>
          current && !/\s$/.test(current) ? `${current} ${text}` : current + text,
        );
        textareaRef.current?.focus();
      },
      focus: () => textareaRef.current?.focus(),
    }),
    [setInput],
  );

  const messageGroups = useMemo(() => groupMessagesByDay(messages), [messages]);
  const showMessageChip = useMemo(() => threadUsesSeveralChips(messages), [messages]);
  const devicesById = useMemo(
    () => new Map(devices.map((device) => [device.id, device])),
    [devices],
  );

  const togglePause = async () => {
    if (!conversation.agent_paused) {
      await control.takeOver();
      return;
    }
    if (onRequestReturn) {
      onRequestReturn();
      return;
    }
    await control.returnToAi(promptReturnEvidence());
  };

  const renderMedia = (message: Message) => {
    if (!message.media_url) return null;

    switch (message.media_type) {
      case "image":
        return (
          <button
            type="button"
            className="mb-2 block overflow-hidden rounded-lg focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-eva-v-action focus-visible:ring-offset-2 focus-visible:ring-offset-eva-v-surface"
            onClick={() => setLightboxUrl(message.media_url)}
            aria-label="Abrir imagem em tela cheia"
          >
            <img
              src={message.media_url}
              alt="Imagem recebida na conversa"
              className="max-h-72 max-w-full cursor-zoom-in object-cover transition-opacity hover:opacity-85"
            />
          </button>
        );
      case "audio":
        return <audio controls src={message.media_url} className="mb-2 max-w-full" />;
      case "document":
        return (
          <a
            href={message.media_url}
            target="_blank"
            rel="noopener noreferrer"
            className="mb-2 flex items-center gap-2 text-sm text-eva-v-action underline-offset-4 hover:underline"
          >
            <Download className="h-4 w-4" aria-hidden="true" />
            Abrir documento
          </a>
        );
      case "video":
        return (
          <video controls src={message.media_url} className="mb-2 max-h-72 max-w-full rounded-lg" />
        );
      default:
        return (
          <a
            href={message.media_url}
            target="_blank"
            rel="noopener noreferrer"
            className="mb-2 flex items-center gap-2 text-sm text-eva-v-action underline-offset-4 hover:underline"
          >
            <ImageIcon className="h-4 w-4" aria-hidden="true" />
            Abrir anexo
          </a>
        );
    }
  };

  const renderVoiceTranscriptionStatus = (message: Message) => {
    if (message.media_type !== "audio") return null;

    if (message.content === "[Áudio recebido — transcrição desativada]") {
      return (
        <Badge variant="outline" className="mb-2 gap-1 text-xs font-normal text-muted-foreground">
          <MicOff className="h-3 w-3" aria-hidden="true" />
          Transcrição desativada para esta operação
        </Badge>
      );
    }

    if (message.content === "[Áudio recebido — transcrição indisponível]") {
      return (
        <Badge variant="outline" className="mb-2 gap-1 text-xs font-normal text-muted-foreground">
          <MicOff className="h-3 w-3" aria-hidden="true" />
          Transcrição indisponível
        </Badge>
      );
    }

    return null;
  };

  const sendBlocked = permission === "denied";
  const slashOpen = slash.open && (quickReplies?.length ?? 0) > 0;

  return (
    <div className="flex min-h-0 min-w-0 flex-1 flex-col">
      {hideHeader ? null : (
        <header className="flex min-h-16 items-center justify-between gap-3 border-b border-eva-v-border bg-eva-v-surface px-3 py-2 md:px-4">
          <div className="flex min-w-0 items-center gap-2 md:gap-3">
            {onBack ? (
              <Button
                variant="ghost"
                size="icon"
                className="shrink-0 md:hidden"
                onClick={onBack}
                aria-label="Voltar para a lista de conversas"
              >
                <ChevronLeft className="h-5 w-5" aria-hidden="true" />
              </Button>
            ) : null}
            <div className="min-w-0">
              <p className="truncate text-sm font-medium">
                {displayPhone(conversation.contact_name || conversation.contact_number)}
              </p>
              <p className="truncate text-xs text-muted-foreground">
                {displayPhone(conversation.contact_number)}
              </p>
            </div>
          </div>
          <Button
            variant={conversation.agent_paused ? "default" : "outline"}
            size="sm"
            onClick={() => void togglePause()}
            disabled={control.busy}
            className="min-h-11 shrink-0 sm:min-h-9"
          >
            {conversation.agent_paused ? (
              <>
                <Play className="mr-1 h-3 w-3" aria-hidden="true" />
                Retomar
              </>
            ) : (
              <>
                <Pause className="mr-1 h-3 w-3" aria-hidden="true" />
                Pausar
              </>
            )}
          </Button>
        </header>
      )}
      {showSaleBar ? (
        <ConversationSaleBar
          conversationId={conversation.id}
          transferred={conversation.status === "transferred"}
        />
      ) : null}

      {showMeta ? (
        <div className="flex flex-wrap items-center gap-2 border-b border-eva-v-border bg-eva-v-surface-raised px-4 py-2 text-xs text-muted-foreground">
          <Badge variant="outline" className="gap-1 font-normal">
            <MessageSquare className="h-3 w-3" aria-hidden="true" />
            {conversation.agents?.name ?? "Agente não identificado"}
          </Badge>
          {conversation.devices?.name && (
            <Badge variant="outline" className="gap-1 font-normal">
              <Smartphone className="h-3 w-3" aria-hidden="true" />
              {conversation.devices.name}
            </Badge>
          )}
          <Badge variant="secondary" className="font-normal">
            {getConversationStateLabel(conversation)}
          </Badge>
        </div>
      ) : null}

      {conversation.agent_paused && (
        <div
          className="bg-warning/20 px-4 py-2 text-center text-xs font-medium text-warning"
          role="status"
        >
          {hideHeader
            ? "Você está respondendo este cliente. A Eva fica em silêncio."
            : "Agente pausado — você está no controle desta conversa."}
        </div>
      )}

      {failedJob?.status === "failed" && (
        <div
          className="flex flex-wrap items-center justify-between gap-2 border-b border-destructive/30 bg-destructive/10 px-4 py-2 text-xs text-destructive"
          role="alert"
        >
          <span>
            O agente não concluiu esta resposta
            {failedJob.safe_error ? `: ${failedJob.safe_error}` : "."}
          </span>
          {onRetryJob ? (
            <Button size="sm" variant="outline" onClick={() => onRetryJob(failedJob.id)}>
              Tentar novamente
            </Button>
          ) : null}
        </div>
      )}

      {topSlot}

      <div
        ref={viewportRef}
        className="min-h-0 flex-1 overflow-y-auto bg-eva-v-surface p-3 md:p-4"
        onScroll={(event) => {
          if (event.currentTarget.scrollTop < 80) void loadOlder();
        }}
        role="log"
        aria-live="polite"
        aria-label="Histórico de mensagens"
      >
        <div className="mx-auto flex w-full max-w-4xl flex-col gap-3">
          {hasOlder && (
            <div className="flex justify-center">
              <Button
                variant="ghost"
                size="sm"
                onClick={() => void loadOlder()}
                disabled={loadingOlder}
              >
                {loadingOlder
                  ? "Carregando mensagens anteriores..."
                  : "Carregar mensagens anteriores"}
              </Button>
            </div>
          )}

          {loading ? (
            <div className="space-y-3 py-4" role="status" aria-label="Carregando mensagens">
              <Skeleton className="h-14 w-2/3" />
              <Skeleton className="ml-auto h-16 w-3/5" />
              <Skeleton className="h-12 w-1/2" />
            </div>
          ) : messageGroups.length === 0 ? (
            <div className="flex min-h-48 flex-col items-center justify-center text-center text-muted-foreground">
              <MessageSquare className="mb-2 h-8 w-8" aria-hidden="true" />
              <p className="text-sm">Ainda não há mensagens nesta conversa.</p>
            </div>
          ) : (
            messageGroups.map((group) => (
              <div key={group.key} className="space-y-3">
                <div className="sticky top-0 z-10 flex justify-center py-1">
                  <span className="rounded-full border border-eva-v-border bg-eva-v-surface-raised px-3 py-1 text-xs font-medium text-muted-foreground">
                    {group.label}
                  </span>
                </div>
                {group.messages.map((message) => {
                  const isOutgoing = message.role === "assistant";
                  const isSystemMessage = message.role === "system";
                  const messageLabel = isOutgoing ? "Enviada pelo agente" : "Recebida do contato";

                  if (isSystemMessage) {
                    return (
                      <p
                        key={message.id}
                        className="px-4 text-center text-xs text-muted-foreground"
                      >
                        {message.content}
                      </p>
                    );
                  }

                  return (
                    <div
                      key={message.id}
                      className={`flex ${isOutgoing ? "justify-end" : "justify-start"}`}
                    >
                      <article
                        className={`max-w-[88%] rounded-2xl px-3 py-2 text-sm sm:max-w-[75%] ${
                          isOutgoing
                            ? "rounded-br-sm border border-eva-v-border bg-eva-v-action-soft text-foreground"
                            : "rounded-bl-sm border border-eva-v-border bg-eva-v-surface-raised text-foreground"
                        }`}
                        aria-label={messageLabel}
                      >
                        {renderMedia(message)}
                        {renderVoiceTranscriptionStatus(message)}
                        {message.content && (
                          <p className="whitespace-pre-wrap break-words">{message.content}</p>
                        )}
                        <div className="mt-1 flex items-center justify-end gap-1 text-xs text-muted-foreground">
                          <span>{messageLabel}</span>
                          {showMessageChip && message.source_device_id ? (
                            <>
                              <span aria-hidden="true">·</span>
                              <span className="inline-flex items-center gap-0.5">
                                <Smartphone className="h-3 w-3" aria-hidden="true" />
                                {describeMessageChip(
                                  devicesById.get(message.source_device_id) ?? null,
                                )}
                              </span>
                            </>
                          ) : null}
                          <span aria-hidden="true">·</span>
                          <time dateTime={message.created_at} title={message.created_at}>
                            {formatMessageTime(message.created_at)}
                          </time>
                        </div>
                      </article>
                    </div>
                  );
                })}
              </div>
            ))
          )}
        </div>
      </div>

      <footer className="border-t border-eva-v-border bg-eva-v-surface p-3">
        {!conversation.agent_paused ? (
          <p className="py-2 text-center text-xs text-muted-foreground" role="status">
            {hideHeader
              ? "A Eva está respondendo. Toque em Assumir conversa para escrever você."
              : "O agente está no controle. Pause o agente para intervir manualmente."}
          </p>
        ) : sendBlocked ? (
          <p className="py-2 text-center text-xs text-destructive" role="alert">
            Você não tem permissão para responder esta conversa. Fale com o gestor da equipe.
          </p>
        ) : (
          <div className="relative mx-auto flex max-w-4xl items-end gap-2">
            {slashOpen ? (
              <QuickReplyPopover
                id={listboxId}
                query={slash.query}
                matches={slash.matches}
                activeIndex={slash.activeIndex}
                onActiveChange={slash.setActiveIndex}
                onPick={slash.pick}
              />
            ) : null}
            <Textarea
              ref={textareaRef}
              value={input}
              onChange={(event) => setInput(event.target.value)}
              onKeyDown={(event) => {
                if (slash.handleKeyDown(event)) return;
                if (event.key === "Enter" && !event.shiftKey) {
                  event.preventDefault();
                  void send();
                }
              }}
              placeholder={
                quickReplies && quickReplies.length > 0
                  ? "Digite uma mensagem ou / para respostas rápidas"
                  : "Digite uma mensagem..."
              }
              className="min-h-11 max-h-32 flex-1 resize-y"
              aria-label="Mensagem para o contato"
              aria-controls={slashOpen && slash.matches.length > 0 ? listboxId : undefined}
              aria-expanded={slashOpen}
            />
            <Button
              size="icon"
              className="size-11 shrink-0"
              onClick={() => void send()}
              disabled={!input.trim() || sending}
              aria-label="Enviar mensagem"
            >
              <Send className="h-4 w-4" aria-hidden="true" />
            </Button>
          </div>
        )}
      </footer>

      <Dialog open={Boolean(lightboxUrl)} onOpenChange={(open) => !open && setLightboxUrl(null)}>
        <DialogContent className="max-h-[96vh] max-w-[96vw] border-0 bg-transparent p-3 shadow-none">
          <DialogTitle className="sr-only">Imagem ampliada da conversa</DialogTitle>
          {lightboxUrl && (
            <img
              src={lightboxUrl}
              alt="Imagem ampliada da conversa"
              className="max-h-[90vh] max-w-[90vw] object-contain"
            />
          )}
        </DialogContent>
      </Dialog>
    </div>
  );
}
