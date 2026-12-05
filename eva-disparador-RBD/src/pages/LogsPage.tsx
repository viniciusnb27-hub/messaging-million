import { useEffect, useState } from "react";
import { format } from "date-fns";
import { ptBR } from "date-fns/locale";
import { ExternalLink, RefreshCw, Search, SlidersHorizontal } from "lucide-react";
import { keepPreviousData, useQuery } from "@tanstack/react-query";
import { Link } from "react-router-dom";
import { supabase } from "@/integrations/supabase/client";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { GlassCard, StatusBadge } from "@/components/eva";
import {
  Sheet,
  SheetContent,
  SheetDescription,
  SheetHeader,
  SheetTitle,
} from "@/components/ui/sheet";
import { ConversationTab } from "@/components/crm/lead-tabs/ConversationTab";
import {
  DirectoriaPageHeader,
  EmptyDataState,
  ErrorDataState,
  FILTER_ALL,
  LoadingState,
  Pagination,
  ResponsiveTable,
  type ResponsiveColumn,
} from "@/components/eva/ds";
import {
  activeFilterCount,
  CONVERSATION_STATUS,
  conversationStatus,
  maskPhone,
} from "@/lib/eva/conversations-list";
import { PERIOD_OPTIONS_WITH_ALL, isAllValue, periodRange } from "@/lib/eva/period-range";
import { sanitizeSearch } from "@/lib/eva/postgrest-search";

type ConversationLog = {
  id: string;
  contact_number: string;
  contact_name: string | null;
  status: string;
  last_message_at: string | null;
  created_at: string;
  agent_paused: boolean;
  agents: { name: string } | null;
  devices: { name: string } | null;
  crm_leads: Array<{ id: string }> | null;
  message_count: number;
};

type ConversationStatus = "active" | "closed" | "paused" | "transferred";

const PAGE_SIZE = 25;

const STATUS_FILTER_OPTIONS = [
  { value: FILTER_ALL, label: "Todos os status" },
  ...Object.entries(CONVERSATION_STATUS).map(([value, { label }]) => ({ value, label })),
];

function FilterField({
  label,
  value,
  onChange,
  options,
}: {
  label: string;
  value: string;
  onChange: (value: string) => void;
  options: Array<{ value: string; label: string }>;
}) {
  return (
    <div className="grid min-w-0 gap-1.5 text-xs font-medium text-muted-foreground">
      <span aria-hidden="true">{label}</span>
      <Select value={value} onValueChange={onChange}>
        <SelectTrigger className="h-11 w-full text-sm text-foreground" aria-label={label}>
          <SelectValue />
        </SelectTrigger>
        <SelectContent>
          {options.map((option) => (
            <SelectItem key={option.value} value={option.value}>
              {option.label}
            </SelectItem>
          ))}
        </SelectContent>
      </Select>
    </div>
  );
}

export default function ConversasPage() {
  const [search, setSearch] = useState("");
  const [debouncedSearch, setDebouncedSearch] = useState("");
  const [statusFilter, setStatusFilter] = useState(FILTER_ALL);
  const [agentFilter, setAgentFilter] = useState(FILTER_ALL);
  const [chipFilter, setChipFilter] = useState(FILTER_ALL);
  const [periodFilter, setPeriodFilter] = useState("30d");
  const [filtersOpen, setFiltersOpen] = useState(false);
  const [page, setPage] = useState(1);
  const [openId, setOpenId] = useState<string | null>(null);

  useEffect(() => {
    const timer = setTimeout(() => setDebouncedSearch(sanitizeSearch(search)), 300);
    return () => clearTimeout(timer);
  }, [search]);

  // Qualquer filtro novo volta para a primeira página.
  useEffect(() => {
    setPage(1);
  }, [debouncedSearch, statusFilter, agentFilter, chipFilter, periodFilter]);

  const agents = useQuery({
    queryKey: ["logs-agents"],
    staleTime: 60_000,
    queryFn: async () => {
      const { data, error } = await supabase.from("agents").select("id, name").order("name");
      if (error) throw error;
      return (data ?? []) as Array<{ id: string; name: string }>;
    },
  });

  const chips = useQuery({
    queryKey: ["logs-chips"],
    staleTime: 60_000,
    queryFn: async () => {
      const { data, error } = await supabase.from("devices").select("id, name").order("name");
      if (error) throw error;
      return (data ?? []) as Array<{ id: string; name: string }>;
    },
  });

  const conversations = useQuery({
    queryKey: [
      "logs-conversations",
      debouncedSearch,
      statusFilter,
      agentFilter,
      chipFilter,
      periodFilter,
      page,
    ],
    placeholderData: keepPreviousData,
    queryFn: async () => {
      let query = supabase
        .from("conversations")
        .select(
          "id, contact_number, contact_name, status, last_message_at, created_at, agent_paused, agents(name), devices(name), crm_leads(id), messages(count)",
          { count: "exact" },
        )
        .order("last_message_at", { ascending: false, nullsFirst: false })
        .range((page - 1) * PAGE_SIZE, page * PAGE_SIZE - 1);
      if (!isAllValue(statusFilter)) query = query.eq("status", statusFilter as ConversationStatus);
      if (!isAllValue(agentFilter)) query = query.eq("agent_id", agentFilter);
      if (!isAllValue(chipFilter)) query = query.eq("device_id", chipFilter);
      const range = periodRange(periodFilter);
      if (range.start) query = query.gte("last_message_at", range.start.toISOString());
      if (range.end) query = query.lte("last_message_at", range.end.toISOString());
      if (debouncedSearch) {
        query = query.or(
          `contact_name.ilike.%${debouncedSearch}%,contact_number.ilike.%${debouncedSearch}%`,
        );
      }
      const { data, error, count } = await query;
      if (error) throw error;
      const rows = (
        (data ?? []) as unknown as Array<
          Omit<ConversationLog, "message_count"> & { messages?: Array<{ count: number }> }
        >
      ).map(({ messages, ...conversation }) => ({
        ...conversation,
        // O banco conta as mensagens de cada conversa; baixar as linhas para contar no
        // navegador parava em 1.000 (contagem errada).
        message_count: messages?.[0]?.count ?? 0,
      }));
      return { rows: rows as ConversationLog[], total: count ?? rows.length };
    },
  });

  const rows = conversations.data?.rows ?? [];
  const total = conversations.data?.total ?? 0;
  const loading = conversations.isLoading;
  const selected = rows.find((row) => row.id === openId) ?? null;
  const selectedLeadId = selected?.crm_leads?.[0]?.id ?? null;
  const filterCount = activeFilterCount({
    agent: agentFilter,
    chip: chipFilter,
    status: statusFilter,
    period: periodFilter,
  });
  const agentOptions = [
    { value: FILTER_ALL, label: "Todos os agentes" },
    ...(agents.data ?? []).map((agent) => ({ value: agent.id, label: agent.name })),
  ];
  const chipOptions = [
    { value: FILTER_ALL, label: "Todos os chips" },
    ...(chips.data ?? []).map((chip) => ({ value: chip.id, label: chip.name })),
  ];

  const columns: ResponsiveColumn<ConversationLog>[] = [
    {
      key: "contact",
      header: "Contato",
      primary: true,
      cell: (c) => (
        <button
          type="button"
          onClick={() => setOpenId(c.id)}
          className="min-h-11 min-w-0 text-left"
          aria-label={`Abrir conversa de ${c.contact_name || "contato sem nome"}`}
        >
          <span className="font-medium">{c.contact_name || "Sem nome"}</span>
          <span className="block text-xs font-normal text-muted-foreground">
            {maskPhone(c.contact_number)}
          </span>
        </button>
      ),
    },
    {
      key: "when",
      header: "Última mensagem",
      className: "whitespace-nowrap text-sm",
      cell: (c) =>
        format(new Date(c.last_message_at ?? c.created_at), "dd/MM/yy HH:mm", { locale: ptBR }),
    },
    {
      key: "agent",
      header: "Agente",
      className: "font-medium",
      cell: (c) => c.agents?.name || "—",
    },
    {
      key: "chip",
      header: "Chip",
      cell: (c) => c.devices?.name || "—",
    },
    {
      key: "status",
      header: "Status",
      cell: (c) => {
        const cfg = conversationStatus(c.status);
        return <StatusBadge tone={cfg.tone}>{cfg.label}</StatusBadge>;
      },
    },
    {
      key: "messages",
      header: "Mensagens",
      className: "text-center",
      cell: (c) => c.message_count,
    },
  ];

  return (
    <div className="space-y-6">
      <DirectoriaPageHeader
        eyebrow="Comercial"
        title="Conversas"
        description="Todas as conversas dos agentes com clientes e contatos. Toque numa conversa para ler e abrir a ficha."
        actions={
          <Button
            variant="outline"
            size="sm"
            onClick={() => {
              void conversations.refetch();
              void agents.refetch();
              void chips.refetch();
            }}
            disabled={conversations.isFetching}
          >
            <RefreshCw
              className={`mr-2 size-4 ${conversations.isFetching ? "animate-spin" : ""}`}
            />
            Atualizar
          </Button>
        }
        meta={[{ label: "Conversas", value: String(total), tone: "info" }]}
      />

      <GlassCard className="space-y-3 p-4">
        <form
          role="search"
          aria-label="Buscar conversas"
          onSubmit={(event) => event.preventDefault()}
          className="flex flex-col gap-3 sm:flex-row"
        >
          <div className="relative min-w-0 flex-1">
            <Search className="absolute left-3 top-1/2 size-4 -translate-y-1/2 text-muted-foreground" />
            <Input
              placeholder="Buscar por nome ou telefone"
              value={search}
              onChange={(event) => setSearch(event.target.value)}
              className="h-11 pl-9 text-sm text-foreground"
              aria-label="Buscar conversas por contato"
            />
          </div>
          <Button
            type="button"
            variant="outline"
            className="h-11"
            aria-expanded={filtersOpen}
            aria-controls="conversas-filtros"
            onClick={() => setFiltersOpen((open) => !open)}
          >
            <SlidersHorizontal className="mr-2 size-4" />
            Filtrar{filterCount ? ` (${filterCount})` : ""}
          </Button>
        </form>
        {filtersOpen ? (
          <div id="conversas-filtros" className="grid gap-3 sm:grid-cols-2 xl:grid-cols-4">
            <FilterField
              label="Período"
              value={periodFilter}
              onChange={setPeriodFilter}
              options={PERIOD_OPTIONS_WITH_ALL}
            />
            <FilterField
              label="Status da conversa"
              value={statusFilter}
              onChange={setStatusFilter}
              options={STATUS_FILTER_OPTIONS}
            />
            <FilterField
              label="Agente"
              value={agentFilter}
              onChange={setAgentFilter}
              options={agentOptions}
            />
            <FilterField
              label="Chip"
              value={chipFilter}
              onChange={setChipFilter}
              options={chipOptions}
            />
          </div>
        ) : null}
      </GlassCard>

      {loading ? (
        <LoadingState rows={3} label="Carregando as conversas" />
      ) : conversations.isError ? (
        <ErrorDataState compact onRetry={() => void conversations.refetch()} />
      ) : (
        <>
          <ResponsiveTable
            caption="Conversas"
            columns={columns}
            rows={rows}
            getRowKey={(c) => c.id}
            empty={
              <EmptyDataState
                title="Nenhuma conversa encontrada"
                description="Ajuste o período, o status ou a busca para localizar conversas."
              />
            }
          />
          {total > PAGE_SIZE ? (
            <Pagination page={page} pageSize={PAGE_SIZE} total={total} onPageChange={setPage} />
          ) : null}
        </>
      )}

      <Sheet open={selected !== null} onOpenChange={(open) => !open && setOpenId(null)}>
        <SheetContent side="right" className="flex w-full flex-col gap-3 sm:max-w-lg">
          <SheetHeader>
            <SheetTitle>{selected?.contact_name || "Conversa"}</SheetTitle>
            <SheetDescription>
              {selected ? maskPhone(selected.contact_number) : ""}
            </SheetDescription>
          </SheetHeader>
          {selected ? (
            <>
              <div className="flex flex-wrap gap-2">
                <Button asChild variant="outline" size="sm" className="h-11">
                  <Link to={`/inbox/${selected.id}`}>
                    <ExternalLink className="mr-2 size-4" />
                    Abrir no Inbox
                  </Link>
                </Button>
                {selectedLeadId ? (
                  <Button asChild variant="outline" size="sm" className="h-11">
                    <Link to={`/crm?lead=${selectedLeadId}`}>Ver ficha do contato</Link>
                  </Button>
                ) : null}
              </div>
              <div className="min-h-0 flex-1 overflow-y-auto">
                {selectedLeadId ? (
                  <ConversationTab
                    leadId={selectedLeadId}
                    conversationId={selected.id}
                    onReconciled={() => void conversations.refetch()}
                  />
                ) : (
                  <EmptyDataState
                    title="Sem ficha no CRM"
                    description="Esta conversa ainda não tem ficha no CRM. Abra no Inbox para ler e responder."
                  />
                )}
              </div>
            </>
          ) : null}
        </SheetContent>
      </Sheet>
    </div>
  );
}
