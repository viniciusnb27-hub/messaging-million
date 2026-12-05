import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { useParams } from "react-router-dom";
import { MessageSquare, Search } from "lucide-react";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Skeleton } from "@/components/ui/skeleton";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { useFranquiaTelasUnificadas } from "@/hooks/useFranquiaTelasUnificadas";
import { useUserRole } from "@/hooks/useUserRole";
import { UnroutedInboundPanel } from "@/components/crm/UnroutedInboundPanel";
import { mostraSemAtendente } from "@/lib/eva/unrouted-inbound";
import { ConversationPane } from "@/components/inbox/ConversationPane";
import {
  CONVERSATION_COLUMNS,
  displayPhone,
  getConversationStateClass,
  getConversationStateLabel,
  type AgentMessageJob,
  type Conversation,
  type Device,
} from "@/components/inbox/types";
import { supabase } from "@/integrations/supabase/client";
import { formatConversationTimestamp } from "@/lib/inboxPresentation";
import { useAuthStore } from "@/stores/authStore";
import { getSelectedEmpresaId } from "@/lib/empresa-selection";

// O envio manual mora em components/inbox; estes dois seguem exportados daqui por compatibilidade.
// eslint-disable-next-line react-refresh/only-export-components
export { hashManualSendContent, resolveManualSendAttempt } from "@/components/inbox/manual-send";

type ConversationFilter = "all" | "active" | "paused" | "transferred" | "replied";
// The list shows the most recent conversations of the company. A prefeitura or
// a big franchise has tens of thousands; the Data API also stops at 1,000 rows,
// so the decorations below must read the same most recent set.
const INBOX_LIST_LIMIT = 500;
// Each message updates its conversation; coalesce bursts into one refresh.
const INBOX_REFRESH_DEBOUNCE_MS = 1_500;

const FILTER_LABELS: Record<ConversationFilter, string> = {
  all: "Todas",
  active: "Ativas",
  replied: "Em conversa",
  paused: "Pausadas",
  transferred: "Transferidas",
};

// eslint-disable-next-line react-refresh/only-export-components
export function getInboxConversationIdentity(
  conversation: Pick<Conversation, "id" | "contact_number" | "device_id" | "agent_id">,
) {
  const normalizedPhone = conversation.contact_number.trim().toLocaleLowerCase("pt-BR");

  if (normalizedPhone && conversation.device_id && conversation.agent_id) {
    return `${normalizedPhone}::${conversation.device_id}::${conversation.agent_id}`;
  }

  return `conversation:${conversation.id}`;
}

// eslint-disable-next-line react-refresh/only-export-components
export function dedupeInboxConversations(conversations: Conversation[]) {
  const latestByIdentity = new Map<string, Conversation>();

  for (const conversation of conversations) {
    const identity = getInboxConversationIdentity(conversation);
    const currentConversation = latestByIdentity.get(identity);

    if (
      !currentConversation ||
      new Date(conversation.last_message_at ?? 0) >
        new Date(currentConversation.last_message_at ?? 0)
    ) {
      latestByIdentity.set(identity, conversation);
    }
  }

  return Array.from(latestByIdentity.values()).sort(
    (a, b) =>
      new Date(b.last_message_at ?? 0).getTime() - new Date(a.last_message_at ?? 0).getTime(),
  );
}

export default function InboxPage({ embedded = false }: { embedded?: boolean } = {}) {
  const { conversationId } = useParams();
  const user = useAuthStore((state) => state.user);
  // Only the selected company's conversations: the owner can read several companies,
  // and without this filter Freemobi/Mondri conversations showed up under MobiMedical.
  const empresaId = getSelectedEmpresaId(user?.id);
  const { isClient, allowedDeviceIds } = useUserRole();
  // Vendedor (flag eva.franquia_telas_unificadas): só as conversas dos leads dele, sem o "Sem
  // atendente" nem o filtro de dispositivos. O escopo do "Sem atendente" também é do banco.
  const vendedorFranquia = useFranquiaTelasUnificadas().vendedor;
  const [conversations, setConversations] = useState<Conversation[]>([]);
  const [repliedConvIds, setRepliedConvIds] = useState<Set<string>>(new Set());
  // Conversa por cliente: conversas antigas mescladas na conversa do cliente saem da lista.
  const [mergedConvIds, setMergedConvIds] = useState<Set<string>>(new Set());
  const [activeConv, setActiveConv] = useState<Conversation | null>(null);
  // Switching company closes the conversation that belonged to the previous one.
  useEffect(() => {
    setActiveConv(null);
  }, [empresaId]);
  const [search, setSearch] = useState("");
  const [filter, setFilter] = useState<ConversationFilter>("all");
  const [deviceFilter, setDeviceFilter] = useState("all");
  const [devices, setDevices] = useState<Device[]>([]);
  const [latestJobs, setLatestJobs] = useState<Map<string, AgentMessageJob>>(new Map());
  const [loadingConversations, setLoadingConversations] = useState(true);
  const [conversationError, setConversationError] = useState<string | null>(null);

  const hasLoadedConversationsRef = useRef(false);
  const [checkingReplies, setCheckingReplies] = useState(true);
  const fetchConversations = useCallback(async () => {
    // Only the first load shows the skeleton; realtime refreshes keep the list on screen.
    if (!hasLoadedConversationsRef.current) setLoadingConversations(true);
    setConversationError(null);

    if (!empresaId) {
      setConversations([]);
      setConversationError("Selecione uma empresa para ver as conversas.");
      setLoadingConversations(false);
      setCheckingReplies(false);
      return;
    }

    const { data, error } = await supabase
      .from("conversations")
      .select(CONVERSATION_COLUMNS)
      .filter("empresa_id", "eq", empresaId)
      .order("last_message_at", { ascending: false })
      .limit(INBOX_LIST_LIMIT);

    if (error) {
      setConversationError("Não foi possível carregar as conversas. Tente novamente.");
      setLoadingConversations(false);
      return;
    }

    const nextConversations = (data ?? []) as unknown as Conversation[];
    setConversations(nextConversations);
    hasLoadedConversationsRef.current = true;
    setLoadingConversations(false);

    if (nextConversations.length === 0) {
      setRepliedConvIds(new Set());
      setLatestJobs(new Map());
      setCheckingReplies(false);
      return;
    }

    // Both reads only decorate the list, so they never hold it on the skeleton
    // nor each other. Each one is embedded per conversation: listing every
    // customer message timed out (500 after 8 s) and the flat job list was
    // capped at 1,000 rows, hiding older failures.
    const loadReplies = async () => {
      const { data: replies, error: repliesError } = await supabase
        .from("conversations")
        .select("id, messages!inner(conversation_id)")
        .filter("empresa_id", "eq", empresaId)
        .eq("messages.role", "user")
        .order("last_message_at", { ascending: false })
        .limit(INBOX_LIST_LIMIT)
        .limit(1, { referencedTable: "messages" });
      if (!repliesError) {
        const replyRows = (replies ?? []) as unknown as Array<{ id: string }>;
        setRepliedConvIds(new Set(replyRows.map((row) => row.id)));
      }
      setCheckingReplies(false);
    };
    const loadJobs = async () => {
      const { data: jobs, error: jobsError } = await supabase
        .from("conversations")
        .select(
          "id, agent_message_jobs(id, conversation_id, status, safe_error, attempt_count, updated_at)",
        )
        .filter("empresa_id", "eq", empresaId)
        .order("last_message_at", { ascending: false })
        .limit(INBOX_LIST_LIMIT)
        .order("updated_at", { referencedTable: "agent_message_jobs", ascending: false })
        .limit(1, { referencedTable: "agent_message_jobs" });
      if (jobsError) return;
      const jobRows = (jobs ?? []) as unknown as Array<{
        id: string;
        agent_message_jobs: AgentMessageJob[] | null;
      }>;
      const jobByConversation = new Map<string, AgentMessageJob>();
      for (const row of jobRows) {
        const latest = row.agent_message_jobs?.[0];
        if (latest) jobByConversation.set(row.id, latest);
      }
      setLatestJobs(jobByConversation);
    };
    // Sem a coluna (migration da conversa por cliente não aplicada) a leitura falha e
    // nenhuma conversa é escondida.
    const loadMerged = async () => {
      const { data: merged, error: mergedError } = await supabase
        .from("conversations")
        .select("id")
        .filter("empresa_id", "eq", empresaId)
        .not("merged_into_conversation_id", "is", null)
        .order("last_message_at", { ascending: false })
        .limit(INBOX_LIST_LIMIT);
      if (mergedError) return;
      const mergedRows = (merged ?? []) as unknown as Array<{ id: string }>;
      setMergedConvIds(new Set(mergedRows.map((row) => row.id)));
    };
    await Promise.all([loadReplies(), loadJobs(), loadMerged()]);
  }, [empresaId]);

  useEffect(() => {
    if (!user) return;

    void fetchConversations();
    let refreshTimer: ReturnType<typeof setTimeout> | undefined;
    const scheduleRefresh = () => {
      if (refreshTimer) return;
      refreshTimer = setTimeout(() => {
        refreshTimer = undefined;
        void fetchConversations();
      }, INBOX_REFRESH_DEBOUNCE_MS);
    };
    const channel = supabase
      .channel(`inbox-conversations-changes-${empresaId ?? "none"}`)
      .on(
        "postgres_changes",
        {
          event: "*",
          schema: "public",
          table: "conversations",
          ...(empresaId ? { filter: `empresa_id=eq.${empresaId}` } : {}),
        },
        scheduleRefresh,
      )
      .on(
        "postgres_changes",
        { event: "*", schema: "public", table: "agent_message_jobs" },
        scheduleRefresh,
      )
      .subscribe();

    return () => {
      if (refreshTimer) clearTimeout(refreshTimer);
      void supabase.removeChannel(channel);
    };
  }, [empresaId, fetchConversations, user]);

  useEffect(() => {
    if (!user) return;

    const loadDevices = async () => {
      const { data } = await supabase.from("devices").select("id, name, phone_number");
      setDevices((data ?? []) as Device[]);
    };

    void loadDevices();
  }, [user]);

  useEffect(() => {
    if (isClient && allowedDeviceIds[0]) {
      setDeviceFilter(allowedDeviceIds[0]);
    }
  }, [allowedDeviceIds, isClient]);

  useEffect(() => {
    if (!conversationId || conversations.length === 0) return;

    const conversation = conversations.find((item) => item.id === conversationId);
    if (conversation) {
      setActiveConv(conversation);
      return;
    }
    // A link to an older conversation, outside the most recent page of the list.
    if (!empresaId) return;
    let cancelled = false;
    void supabase
      .from("conversations")
      .select(CONVERSATION_COLUMNS)
      .filter("empresa_id", "eq", empresaId)
      .eq("id", conversationId)
      .maybeSingle()
      .then(({ data }) => {
        if (!cancelled && data) setActiveConv(data as unknown as Conversation);
      });
    return () => {
      cancelled = true;
    };
  }, [conversationId, conversations, empresaId]);

  const filteredConversations = useMemo(() => {
    const normalizedSearch = search.trim().toLocaleLowerCase("pt-BR");
    const matchingConversations = conversations.filter((conversation) => {
      const searchableText =
        `${conversation.contact_name ?? ""} ${conversation.contact_number}`.toLocaleLowerCase(
          "pt-BR",
        );
      const matchesSearch = !normalizedSearch || searchableText.includes(normalizedSearch);
      const matchesFilter =
        filter === "all" ||
        (filter === "active" && conversation.status === "active" && !conversation.agent_paused) ||
        (filter === "replied" &&
          conversation.status === "active" &&
          repliedConvIds.has(conversation.id)) ||
        (filter === "paused" && conversation.agent_paused) ||
        (filter === "transferred" && conversation.status === "transferred");
      const matchesDevice = deviceFilter === "all" || conversation.device_id === deviceFilter;
      const isMerged = mergedConvIds.has(conversation.id);
      return matchesSearch && matchesFilter && matchesDevice && !isMerged;
    });

    return dedupeInboxConversations(matchingConversations);
  }, [conversations, deviceFilter, filter, mergedConvIds, repliedConvIds, search]);

  const handleConversationChange = useCallback((next: Conversation) => {
    setActiveConv(next);
    setConversations((currentConversations) =>
      currentConversations.map((conversation) =>
        conversation.id === next.id
          ? { ...conversation, agent_paused: next.agent_paused }
          : conversation,
      ),
    );
  }, []);

  const retryAgentJob = async (jobId: string) => {
    const { error } = await supabase.rpc("retry_agent_message_job", { p_job_id: jobId });
    if (error) {
      toast.error("Não foi possível reprocessar a resposta do agente.");
      return;
    }
    toast.success("Resposta recolocada na fila.");
    await fetchConversations();
  };

  return (
    <div
      className={
        embedded
          ? "flex h-[calc(100dvh-7rem)] min-h-[32rem] overflow-hidden bg-background"
          : "flex h-[calc(100dvh-4rem)] min-h-[32rem] -mx-5 -my-5 overflow-hidden border-y bg-background md:-mx-7 md:-my-7"
      }
    >
      <aside
        className={`flex min-w-0 flex-col border-r bg-background md:w-80 md:shrink-0 ${
          activeConv ? "hidden md:flex" : "w-full"
        }`}
        aria-label="Lista de conversas"
      >
        <div className="space-y-3 border-b p-3">
          <div className="relative">
            <Search
              className="absolute left-3 top-2.5 h-4 w-4 text-muted-foreground"
              aria-hidden="true"
            />
            <Input
              value={search}
              onChange={(event) => setSearch(event.target.value)}
              placeholder="Buscar por nome ou número"
              className="h-9 pl-9"
              aria-label="Buscar conversas por nome ou número"
            />
          </div>

          <div className="flex flex-wrap gap-1" aria-label="Filtrar conversas por estado">
            {(["all", "active", "replied", "paused", "transferred"] as const).map((item) => (
              <button
                key={item}
                type="button"
                onClick={() => setFilter(item)}
                aria-pressed={filter === item}
                className={`rounded-md px-2 py-1 text-xs transition-colors focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring ${
                  filter === item
                    ? "bg-primary text-primary-foreground"
                    : "text-muted-foreground hover:bg-muted"
                }`}
              >
                {FILTER_LABELS[item]}
              </button>
            ))}
          </div>

          {mostraSemAtendente({ isClient }) ? <UnroutedInboundPanel devices={devices} /> : null}

          {devices.length > 0 && !isClient && !vendedorFranquia && (
            <Select value={deviceFilter} onValueChange={setDeviceFilter}>
              <SelectTrigger className="h-8 text-xs" aria-label="Filtrar por dispositivo">
                <SelectValue placeholder="Todos os dispositivos" />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value="all">Todos os dispositivos</SelectItem>
                {devices.map((device) => (
                  <SelectItem key={device.id} value={device.id}>
                    {device.name}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          )}
        </div>

        <div className="min-h-0 flex-1 overflow-y-auto" aria-live="polite">
          {loadingConversations ? (
            <div className="space-y-3 p-3" role="status" aria-label="Carregando conversas">
              {Array.from({ length: 6 }, (_, index) => (
                <div key={index} className="flex gap-3">
                  <Skeleton className="h-10 w-10 shrink-0 rounded-full" />
                  <div className="min-w-0 flex-1 space-y-2">
                    <Skeleton className="h-3 w-3/5" />
                    <Skeleton className="h-3 w-2/5" />
                  </div>
                </div>
              ))}
            </div>
          ) : conversationError ? (
            <div className="flex h-full flex-col items-center justify-center gap-3 px-6 text-center">
              <MessageSquare className="h-8 w-8 text-destructive" aria-hidden="true" />
              <p className="text-sm text-muted-foreground">{conversationError}</p>
              <Button variant="outline" size="sm" onClick={() => void fetchConversations()}>
                Tentar novamente
              </Button>
            </div>
          ) : filteredConversations.length === 0 && filter === "replied" && checkingReplies ? (
            <p className="p-4 text-center text-sm text-muted-foreground" role="status">
              Procurando conversas em que o cliente respondeu…
            </p>
          ) : filteredConversations.length === 0 ? (
            <div className="flex h-full flex-col items-center justify-center px-6 text-center">
              <MessageSquare className="mb-2 h-8 w-8 text-muted-foreground" aria-hidden="true" />
              <p className="text-sm font-medium">Nenhuma conversa encontrada</p>
              <p className="mt-1 text-xs text-muted-foreground">
                Ajuste a busca ou os filtros para ver outros atendimentos.
              </p>
            </div>
          ) : (
            filteredConversations.map((conversation) => {
              const title = displayPhone(conversation.contact_name || conversation.contact_number);
              const active = activeConv?.id === conversation.id;
              const latestJob = latestJobs.get(conversation.id);

              return (
                <button
                  key={conversation.id}
                  type="button"
                  onClick={() => setActiveConv(conversation)}
                  aria-current={active ? "page" : undefined}
                  className={`w-full border-b p-3 text-left transition-colors focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-inset focus-visible:ring-ring ${
                    active ? "bg-muted" : "hover:bg-muted/60"
                  }`}
                >
                  <div className="flex items-center gap-3">
                    <div className="relative flex h-10 w-10 shrink-0 items-center justify-center rounded-full bg-primary/10 text-sm font-semibold text-primary">
                      {title[0]?.toUpperCase() ?? "?"}
                      <span
                        className={`absolute -bottom-0.5 -right-0.5 h-3 w-3 rounded-full border-2 border-background ${getConversationStateClass(conversation)}`}
                        aria-label={getConversationStateLabel(conversation)}
                      />
                    </div>
                    <div className="min-w-0 flex-1">
                      <div className="flex items-center gap-2">
                        <p className="truncate text-sm font-medium">{title}</p>
                        {conversation.agent_paused && (
                          <span className="shrink-0 text-[10px] font-semibold uppercase tracking-wide text-warning">
                            Manual
                          </span>
                        )}
                      </div>
                      <p className="truncate text-xs text-muted-foreground">
                        {conversation.agents?.name ?? "Agente não identificado"}
                      </p>
                      {latestJob?.status === "failed" && (
                        <p className="mt-1 truncate text-[11px] font-medium text-destructive">
                          Falha na automação
                        </p>
                      )}
                    </div>
                    <time
                      className="shrink-0 text-xs text-muted-foreground"
                      dateTime={conversation.last_message_at ?? undefined}
                      title={conversation.last_message_at ?? undefined}
                    >
                      {formatConversationTimestamp(conversation.last_message_at)}
                    </time>
                  </div>
                </button>
              );
            })
          )}
        </div>
      </aside>

      <section className={`min-w-0 flex-1 flex-col ${activeConv ? "flex" : "hidden md:flex"}`}>
        {!activeConv ? (
          <div className="flex flex-1 items-center justify-center px-6 text-center text-muted-foreground">
            <div>
              <MessageSquare className="mx-auto mb-3 h-12 w-12" aria-hidden="true" />
              <p className="font-medium">Selecione uma conversa</p>
              <p className="mt-1 text-sm">Os detalhes do atendimento aparecerão aqui.</p>
            </div>
          </div>
        ) : (
          <ConversationPane
            key={activeConv.id}
            conversation={activeConv}
            onConversationChange={handleConversationChange}
            devices={devices}
            failedJob={latestJobs.get(activeConv.id) ?? null}
            onRetryJob={(jobId) => void retryAgentJob(jobId)}
            onBack={() => setActiveConv(null)}
            showSaleBar={!isClient}
            showMeta
          />
        )}
      </section>
    </div>
  );
}
