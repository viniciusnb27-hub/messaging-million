import { useCallback, useEffect, useState } from "react";
import {
  CalendarClock,
  Ellipsis,
  MessageSquare,
  Phone,
  Play,
  Send,
  UserRound,
  Undo2,
  Wallet,
} from "lucide-react";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { Skeleton } from "@/components/ui/skeleton";
import { ConversationPane } from "@/components/inbox/ConversationPane";
import { CONVERSATION_COLUMNS, type Conversation, type Device } from "@/components/inbox/types";
import { useConversationControl } from "@/components/inbox/useConversationControl";
import { BottomSheet } from "@/components/eva/vender/BottomSheet";
import { AiBriefHeader } from "@/components/eva/vender/AiBriefHeader";
import { ClienteTab } from "@/components/eva/vender/ClienteTab";
import { ProposalPanel } from "@/components/eva/vender/ProposalPanel";
import { ReturnToAiForm, type ReturnToAiValues } from "@/components/eva/vender/ReturnToAiForm";
import { supabase } from "@/integrations/supabase/client";
import { fetchHandoffBriefs, type HandoffBrief } from "@/lib/eva/seller-handoff-client";
import { fetchQuickReplies, type QuickReply } from "@/lib/eva/seller-tools-client";
import { callEvaV11Command } from "@/lib/eva/v11/api";
import {
  NEXT_ACTION_PRESETS,
  type CockpitTab,
  type NextActionPresetKey,
  type VenderProductCode,
} from "@/lib/eva/vender/contract";
import { cn } from "@/lib/utils";

export type CockpitLead = {
  id: string;
  contactName: string;
  contactNumber: string | null;
  conversationId: string | null;
  productCode: VenderProductCode | null;
};

export type LeadCockpitProps = {
  empresaId: string;
  lead: CockpitLead;
  tab: CockpitTab;
  onTabChange: (tab: CockpitTab) => void;
};

const TABS: ReadonlyArray<{ key: CockpitTab; label: string; icon: typeof MessageSquare }> = [
  { key: "conversa", label: "Conversa", icon: MessageSquare },
  { key: "venda", label: "Venda", icon: Wallet },
  { key: "cliente", label: "Cliente", icon: UserRound },
];

const AVISO_SEM_CONVERSA_VENDEDOR =
  "Este cliente ainda não falou com a Eva. Monte a proposta na aba Venda e envie: a Eva confirma a venda com ele no WhatsApp.";

/** Ligar e WhatsApp do cliente, no cabeçalho do atendimento (alvos de 44 px). */
export function LeadContactActions({
  name,
  number,
  hasConversation,
  onWhatsapp,
}: {
  name: string;
  number: string | null;
  hasConversation: boolean;
  onWhatsapp: () => void;
}) {
  const digits = (number ?? "").replace(/D/g, "");
  const international =
    digits.length === 10 || digits.length === 11 ? `55${digits}` : digits || null;
  if (!international && !hasConversation) return null;
  return (
    <div className="flex shrink-0 items-center gap-1">
      {international ? (
        <Button asChild variant="outline" className="min-h-11 min-w-11 px-3">
          <a href={`tel:+${international}`} aria-label={`Ligar para ${name}`}>
            <Phone className="size-4 sm:mr-1" aria-hidden="true" />
            <span className="max-sm:sr-only">Ligar</span>
          </a>
        </Button>
      ) : null}
      {hasConversation ? (
        <Button
          type="button"
          variant="outline"
          className="min-h-11 min-w-11 px-3"
          aria-label={`Abrir o WhatsApp de ${name}`}
          onClick={onWhatsapp}
        >
          <MessageSquare className="size-4 sm:mr-1" aria-hidden="true" />
          <span className="max-sm:sr-only">WhatsApp</span>
        </Button>
      ) : null}
    </div>
  );
}

const SAO_PAULO_OFFSET_MS = 3 * 60 * 60 * 1000;

/** Horário da próxima ação. "Amanhã 9h" vale em Brasília, não no fuso do aparelho. */
function nextActionAt(key: NextActionPresetKey, now: Date): string {
  const hour = 60 * 60 * 1000;
  if (key === "in_1h") return new Date(now.getTime() + hour).toISOString();
  if (key === "in_3d") return new Date(now.getTime() + 72 * hour).toISOString();
  if (key === "in_1w") return new Date(now.getTime() + 168 * hour).toISOString();
  const tomorrow = new Date(now.getTime() - SAO_PAULO_OFFSET_MS + 24 * hour);
  const day = tomorrow.toISOString().slice(0, 10);
  return new Date(`${day}T09:00:00-03:00`).toISOString();
}

/** Lê a conversa do lead sob RLS. `null` = o lead não tem conversa visível para este usuário. */
function useLeadConversation(empresaId: string, conversationId: string | null) {
  const [conversation, setConversation] = useState<Conversation | null>(null);
  const [loading, setLoading] = useState(Boolean(conversationId));
  const [failed, setFailed] = useState(false);
  const [attempt, setAttempt] = useState(0);

  useEffect(() => {
    if (!conversationId) {
      setConversation(null);
      setLoading(false);
      setFailed(false);
      return;
    }
    let cancelled = false;
    setLoading(true);
    setFailed(false);
    void supabase
      .from("conversations")
      .select(CONVERSATION_COLUMNS)
      .filter("empresa_id", "eq", empresaId)
      .eq("id", conversationId)
      .maybeSingle()
      .then(({ data, error }) => {
        if (cancelled) return;
        setFailed(Boolean(error));
        setConversation(error ? null : ((data ?? null) as unknown as Conversation | null));
        setLoading(false);
      });
    return () => {
      cancelled = true;
    };
  }, [attempt, conversationId, empresaId]);

  const retry = useCallback(() => setAttempt((current) => current + 1), []);
  return { conversation, setConversation, loading, failed, retry };
}

function useLeadBrief(empresaId: string, leadId: string) {
  const [brief, setBrief] = useState<HandoffBrief | null>(null);
  const [loading, setLoading] = useState(true);
  const [failed, setFailed] = useState(false);
  const [attempt, setAttempt] = useState(0);

  useEffect(() => {
    let cancelled = false;
    setLoading(true);
    setFailed(false);
    fetchHandoffBriefs(empresaId, [leadId])
      .then((briefs) => {
        if (!cancelled) setBrief(briefs.get(leadId) ?? null);
      })
      .catch(() => {
        if (!cancelled) setFailed(true);
      })
      .finally(() => {
        if (!cancelled) setLoading(false);
      });
    return () => {
      cancelled = true;
    };
  }, [attempt, empresaId, leadId]);

  const retry = useCallback(() => setAttempt((current) => current + 1), []);
  return { brief, loading, failed, retry };
}

/** Respostas rápidas e aparelhos são apoio: se falharem, a conversa segue sem eles. */
function useConversationSupport(empresaId: string) {
  const [quickReplies, setQuickReplies] = useState<QuickReply[]>([]);
  const [devices, setDevices] = useState<Device[]>([]);

  useEffect(() => {
    let cancelled = false;
    fetchQuickReplies(empresaId)
      .then((view) => {
        if (!cancelled && view.enabled) setQuickReplies(view.items.filter((item) => item.active));
      })
      .catch(() => undefined);
    void supabase
      .from("devices")
      .select("id, name, phone_number")
      .then(({ data }) => {
        if (!cancelled) setDevices((data ?? []) as Device[]);
      });
    return () => {
      cancelled = true;
    };
  }, [empresaId]);

  return { quickReplies, devices };
}

function NextActionList({
  empresaId,
  leadId,
  onDone,
}: {
  empresaId: string;
  leadId: string;
  onDone: () => void;
}) {
  const [saving, setSaving] = useState(false);

  const choose = async (key: NextActionPresetKey) => {
    setSaving(true);
    try {
      await callEvaV11Command("eva_seller_set_next_action", {
        p_empresa_id: empresaId,
        p_lead_id: leadId,
        p_next_action_at: nextActionAt(key, new Date()),
        p_reason: null,
      });
      toast.success("Próxima ação marcada. O cliente volta para a sua fila na hora certa.");
      onDone();
    } catch {
      toast.error("Não foi possível marcar a próxima ação. Tente de novo.");
    } finally {
      setSaving(false);
    }
  };

  return (
    <div>
      <p className="flex items-center gap-2 px-1 pb-1 text-sm font-semibold">
        <CalendarClock className="h-4 w-4" aria-hidden="true" />
        Próxima ação
      </p>
      <p className="px-1 pb-2 text-xs text-muted-foreground">Quando falar com este cliente?</p>
      <ul>
        {NEXT_ACTION_PRESETS.map((preset) => (
          <li key={preset.key}>
            <Button
              variant="ghost"
              className="min-h-11 w-full justify-start"
              disabled={saving}
              onClick={() => void choose(preset.key)}
            >
              {preset.label}
            </Button>
          </li>
        ))}
      </ul>
    </div>
  );
}

/**
 * Cockpit do lead: conversa + resumo da IA + venda + cliente numa tela só.
 * Desktop: duas colunas (conversa | Venda e Cliente). Celular: uma coluna com abas inferiores
 * e uma barra de ação com um botão principal e "Mais".
 */
export function LeadCockpit({ empresaId, lead, tab, onTabChange }: LeadCockpitProps) {
  const { conversation, setConversation, loading, failed, retry } = useLeadConversation(
    empresaId,
    lead.conversationId,
  );
  const brief = useLeadBrief(empresaId, lead.id);
  const { quickReplies, devices } = useConversationSupport(empresaId);
  const [returnOpen, setReturnOpen] = useState(false);
  const [moreOpen, setMoreOpen] = useState(false);
  const control = useConversationControl(conversation, setConversation);

  const sidePanel: "venda" | "cliente" = tab === "cliente" ? "cliente" : "venda";
  const canReturn = Boolean(conversation?.agent_paused);
  const canTakeOver = Boolean(conversation) && !conversation?.agent_paused;
  const briefCaptured = brief.brief?.captured;
  const livesNumber = Number.parseInt(briefCaptured?.vidas ?? "", 10);
  const capturedType = briefCaptured?.tipoCliente ?? "";
  const captured = {
    lives: Number.isFinite(livesNumber) && livesNumber > 0 ? livesNumber : null,
    kind: /empresa|pj|cnpj/i.test(capturedType)
      ? ("COMPANY" as const)
      : /pf|pessoa|mei|fisica|física/i.test(capturedType)
        ? ("PERSON" as const)
        : null,
  };

  const submitReturn = async (values: ReturnToAiValues) =>
    control.returnToAi({ ...values, expectation: "" });

  const conversationColumn = (() => {
    if (loading) {
      return (
        <div className="space-y-3 p-4" role="status" aria-label="Carregando a conversa">
          <Skeleton className="h-16 w-full" />
          <Skeleton className="h-14 w-2/3" />
          <Skeleton className="ml-auto h-14 w-3/5" />
        </div>
      );
    }
    if (failed) {
      return (
        <div className="flex flex-1 flex-col items-center justify-center gap-3 p-6 text-center">
          <MessageSquare className="h-8 w-8 text-destructive" aria-hidden="true" />
          <p className="text-sm text-muted-foreground">
            Não foi possível carregar a conversa. Tente novamente.
          </p>
          <Button variant="outline" className="min-h-11" onClick={retry}>
            Tentar novamente
          </Button>
        </div>
      );
    }
    if (!conversation) {
      return (
        <div className="flex flex-1 flex-col items-center justify-center gap-4 p-6 text-center">
          <MessageSquare className="h-10 w-10 text-muted-foreground" aria-hidden="true" />
          <p className="max-w-prose text-sm" role="status">
            {AVISO_SEM_CONVERSA_VENDEDOR}
          </p>
          <Button className="min-h-11" onClick={() => onTabChange("venda")}>
            <Send className="mr-1 h-4 w-4" aria-hidden="true" />
            Montar proposta
          </Button>
        </div>
      );
    }
    return (
      <ConversationPane
        key={conversation.id}
        conversation={conversation}
        onConversationChange={setConversation}
        devices={devices}
        onRequestReturn={() => setReturnOpen(true)}
        quickReplies={quickReplies}
        checkSendPermission
        hideHeader
        topSlot={
          <AiBriefHeader
            brief={brief.brief}
            loading={brief.loading}
            failed={brief.failed}
            onRetry={brief.retry}
          />
        }
      />
    );
  })();

  return (
    <div
      className="flex h-full min-h-0 flex-col overflow-hidden rounded-[1.35rem] border border-eva-v-border bg-eva-v-surface"
      data-testid="lead-cockpit"
    >
      <div className="flex min-h-0 flex-1">
        <section
          aria-label="Conversa"
          className={cn(
            "min-h-0 min-w-0 flex-1 flex-col lg:flex",
            tab === "conversa" ? "flex" : "hidden",
          )}
        >
          {conversationColumn}
        </section>

        <aside
          aria-label="Venda e cliente"
          className={cn(
            "min-h-0 min-w-0 flex-col bg-eva-v-surface-raised lg:flex lg:w-[380px] lg:shrink-0 lg:border-l lg:border-eva-v-border",
            tab === "conversa" ? "hidden" : "flex flex-1",
          )}
        >
          <div
            role="tablist"
            aria-label="Painel do cliente"
            className="hidden border-b border-eva-v-border lg:flex"
          >
            {TABS.filter((item) => item.key !== "conversa").map((item) => (
              <button
                key={item.key}
                type="button"
                role="tab"
                aria-selected={sidePanel === item.key}
                onClick={() => onTabChange(item.key)}
                className={cn(
                  "min-h-11 flex-1 border-b-2 px-3 text-sm font-medium focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-eva-v-action focus-visible:ring-offset-2 focus-visible:ring-offset-eva-v-surface",
                  sidePanel === item.key
                    ? "border-eva-v-action text-foreground"
                    : "border-transparent text-muted-foreground hover:text-foreground",
                )}
              >
                {item.label}
              </button>
            ))}
          </div>
          <div className="min-h-0 flex-1 overflow-y-auto p-3 lg:p-4">
            {sidePanel === "venda" ? (
              <ProposalPanel
                empresaId={empresaId}
                leadId={lead.id}
                contactName={lead.contactName}
                productCode={lead.productCode}
                conversationId={lead.conversationId}
                captured={captured}
                contactNumber={lead.contactNumber}
              />
            ) : (
              <ClienteTab
                empresaId={empresaId}
                leadId={lead.id}
                contactName={lead.contactName}
                contactNumber={lead.contactNumber}
              />
            )}
          </div>
        </aside>
      </div>

      <div
        className={cn(
          "flex h-16 shrink-0 items-center gap-2 border-t border-eva-v-border bg-eva-v-surface-raised px-4 py-3",
          tab === "venda" && "max-lg:hidden",
        )}
        role="toolbar"
        aria-label="Ações do atendimento"
      >
        <Button
          className="min-h-11 w-full bg-eva-v-action text-eva-v-action-foreground hover:bg-eva-v-action/90 focus-visible:ring-eva-v-action focus-visible:ring-offset-2 focus-visible:ring-offset-eva-v-surface"
          onClick={() => onTabChange("venda")}
        >
          <Send className="mr-1 h-4 w-4" aria-hidden="true" />
          Montar proposta
        </Button>
        <Button
          variant="outline"
          className="min-h-11 shrink-0 border-eva-v-border focus-visible:ring-eva-v-action focus-visible:ring-offset-2 focus-visible:ring-offset-eva-v-surface"
          onClick={() => setMoreOpen(true)}
          aria-haspopup="dialog"
        >
          <Ellipsis className="mr-1 h-4 w-4" aria-hidden="true" />
          Mais
        </Button>
      </div>

      <nav
        aria-label="Abas do atendimento"
        className="flex shrink-0 border-t border-eva-v-border bg-eva-v-surface-raised lg:hidden"
      >
        {TABS.map((item) => {
          const Icon = item.icon;
          const active = tab === item.key;
          return (
            <button
              key={item.key}
              type="button"
              aria-current={active ? "page" : undefined}
              onClick={() => onTabChange(item.key)}
              className={cn(
                "relative flex min-h-14 flex-1 flex-col items-center justify-center gap-0.5 text-xs font-medium focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-inset focus-visible:ring-eva-v-action",
                active
                  ? "bg-eva-v-action-soft font-semibold text-foreground before:absolute before:inset-x-4 before:top-0 before:h-[3px] before:rounded-full before:bg-eva-v-action"
                  : "text-muted-foreground",
              )}
            >
              <Icon className="h-5 w-5" aria-hidden="true" />
              {item.label}
            </button>
          );
        })}
      </nav>

      <BottomSheet open={moreOpen} onOpenChange={setMoreOpen} title="Mais opções do atendimento">
        <div className="space-y-4">
          {canTakeOver ? (
            <Button
              variant="outline"
              className="min-h-11 w-full justify-start"
              disabled={control.busy}
              onClick={() => {
                setMoreOpen(false);
                void control.takeOver();
              }}
            >
              <Play className="mr-1 h-4 w-4" aria-hidden="true" />
              Assumir conversa
            </Button>
          ) : null}
          <NextActionList
            empresaId={empresaId}
            leadId={lead.id}
            onDone={() => setMoreOpen(false)}
          />
          <div>
            <Button
              variant="outline"
              className="min-h-11 w-full justify-start"
              onClick={() => {
                setMoreOpen(false);
                setReturnOpen(true);
              }}
              disabled={!canReturn}
              aria-describedby={canReturn ? undefined : "devolver-motivo"}
            >
              <Undo2 className="mr-1 h-4 w-4" aria-hidden="true" />
              Devolver à Eva
            </Button>
            {canReturn ? null : (
              <p id="devolver-motivo" className="px-1 pt-1 text-xs text-muted-foreground">
                {conversation
                  ? "A Eva já está no controle desta conversa."
                  : "Este cliente ainda não tem conversa para devolver."}
              </p>
            )}
          </div>
        </div>
      </BottomSheet>

      <ReturnToAiForm
        open={returnOpen}
        onOpenChange={setReturnOpen}
        onSubmit={submitReturn}
        busy={control.busy}
      />
    </div>
  );
}
