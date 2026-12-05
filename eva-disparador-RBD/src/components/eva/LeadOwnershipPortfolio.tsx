import { useMemo, useState } from "react";
import { useFranquiaTelasUnificadas } from "@/hooks/useFranquiaTelasUnificadas";
import { nomeDeExibicaoDoLead, useNomesDeCadastro } from "@/lib/eva/lead-display-name";
import { ArrowUpRight, UsersRound } from "lucide-react";
import { Link } from "react-router-dom";
import { useInfiniteQuery, useQuery } from "@tanstack/react-query";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { EmptyState, GlassCard } from "@/components/eva";
import { ClientStatusBadge as StatusPill } from "@/components/eva/ds/ClientStatusBadge";
import {
  CLIENT_STATUSES,
  CLIENT_STATUS_LABEL,
  type ClientStatus,
} from "@/components/eva/ds/client-status";
import { LeadOwnerTransferDialog } from "@/components/eva/LeadOwnerTransferDialog";
import { supabase } from "@/integrations/supabase/client";
import {
  CUSTOMER_COCKPIT_PAGE_SIZE,
  customerCockpitCursorFilter,
  describeCustomerCockpitError,
  nextCustomerCockpitCursor,
  type CustomerCockpitCursor,
} from "@/lib/eva/customer-cockpit-query";
import {
  CHANNEL_LABELS,
  EMPTY_LEAD_OWNERSHIP_FILTERS,
  LEAD_CHANNELS,
  OWNER_KINDS,
  OWNER_KIND_LABELS,
  STATUS_FILTER_ID_LIMIT,
  describeChannel,
  describeCommission,
  describeCostCenter,
  describeLeadOwner,
  fetchClientStatuses,
  idsOfClients,
  idsWithStatus,
  fetchLeadAttributions,
  fetchLeadIdsByAttribution,
  type LeadAttribution,
  type LeadChannel,
  type LeadOwnerKind,
  type LeadOwnershipFilters,
} from "@/lib/eva/lead-ownership";

// Sem embed: eva_lead_attribution não tem FK para crm_leads, então o PostgREST responderia 400.
type PortfolioQuery = PromiseLike<{
  data: unknown;
  error: { message?: string; code?: string } | null;
}> & {
  eq(column: string, value: unknown): PortfolioQuery;
  ilike(column: string, pattern: string): PortfolioQuery;
  in(column: string, values: readonly unknown[]): PortfolioQuery;
  or(filter: string): PortfolioQuery;
  order(column: string, options?: { ascending?: boolean }): PortfolioQuery;
  limit(count: number): PortfolioQuery;
};
const client = supabase as unknown as {
  from(name: string): { select(columns: string): PortfolioQuery };
};

export type PortfolioLead = {
  id: string;
  contact_name: string;
  contact_number: string | null;
  primary_email: string | null;
  lifecycle_status: string;
  assigned_seller_id: string | null;
  next_action_at: string | null;
  value: number | null;
  updated_at: string;
  attribution: LeadAttribution | null;
};

function narrowIds(a: string[] | null, b: string[] | null) {
  if (!a) return b;
  if (!b) return a;
  const keep = new Set(b);
  return a.filter((id) => keep.has(id));
}

const LEAD_COLUMNS =
  "id,contact_name,contact_number,primary_email,lifecycle_status,assigned_seller_id,next_action_at,value,updated_at";

/**
 * Carteira de leads/clientes com dono, canal, comissão, centro de custo e status.
 * A RLS de crm_leads decide quem vê o quê (a revenda só vê os próprios leads);
 * `clientsOnly` restringe a quem tem status de cliente.
 */
export function useLeadPortfolio({
  empresaId,
  ownOnlyUserId,
  filters,
  clientsOnly = false,
}: {
  empresaId: string | null | undefined;
  ownOnlyUserId?: string | null;
  filters: LeadOwnershipFilters;
  clientsOnly?: boolean;
}) {
  const needsAllStatuses = Boolean(filters.status) || clientsOnly;
  const allStatuses = useQuery({
    queryKey: ["eva-client-status-all", empresaId],
    enabled: Boolean(empresaId) && needsAllStatuses,
    staleTime: 30_000,
    retry: false,
    queryFn: () => fetchClientStatuses(empresaId as string, null),
  });
  const statusIds = useMemo(() => {
    if (!allStatuses.data?.available) return null;
    if (filters.status) return idsWithStatus(allStatuses.data, filters.status);
    if (clientsOnly) return idsOfClients(allStatuses.data);
    return null;
  }, [allStatuses.data, filters.status, clientsOnly]);

  const pages = useInfiniteQuery({
    queryKey: [
      "eva-lead-portfolio",
      empresaId,
      ownOnlyUserId ?? "empresa",
      filters,
      clientsOnly,
      statusIds?.ids.join(",") ?? "",
      allStatuses.data?.available ?? null,
    ],
    enabled: Boolean(empresaId) && (!needsAllStatuses || allStatuses.isFetched),
    staleTime: 15_000,
    initialPageParam: null as CustomerCockpitCursor | null,
    getNextPageParam: (lastPage: PortfolioLead[]) => nextCustomerCockpitCursor(lastPage),
    queryFn: async ({ pageParam }) => {
      if (statusIds && statusIds.ids.length === 0) return [] as PortfolioLead[];
      const byAttribution = await fetchLeadIdsByAttribution(empresaId as string, filters);
      const filterIds = narrowIds(statusIds?.ids ?? null, byAttribution?.ids ?? null);
      if (filterIds && filterIds.length === 0) return [] as PortfolioLead[];
      let request = client.from("crm_leads").select(LEAD_COLUMNS).eq("empresa_id", empresaId);
      if (ownOnlyUserId) request = request.eq("assigned_seller_id", ownOnlyUserId);
      if (filterIds) request = request.in("id", filterIds);
      else if (clientsOnly) request = request.eq("lifecycle_status", "converted");
      if (pageParam) request = request.or(customerCockpitCursorFilter(pageParam));
      const { data, error } = await request
        .order("updated_at", { ascending: false })
        .order("id", { ascending: false })
        .limit(CUSTOMER_COCKPIT_PAGE_SIZE);
      if (error) throw new Error(describeCustomerCockpitError(error));
      const leads = (data ?? []) as Array<Omit<PortfolioLead, "attribution">>;
      const attributions = await fetchLeadAttributions(leads.map((lead) => lead.id));
      return leads.map((lead) => ({ ...lead, attribution: attributions.get(lead.id) ?? null }));
    },
  });

  const rows = useMemo(() => pages.data?.pages.flat() ?? [], [pages.data]);
  const ids = rows.map((row) => row.id);
  const rowStatuses = useQuery({
    queryKey: ["eva-client-status", empresaId, ids.join(",")],
    enabled: Boolean(empresaId) && ids.length > 0 && !allStatuses.data,
    staleTime: 15_000,
    retry: false,
    queryFn: () => fetchClientStatuses(empresaId as string, ids),
  });
  const lookup = allStatuses.data ?? rowStatuses.data ?? null;

  return {
    rows,
    isLoading: pages.isLoading || (needsAllStatuses && allStatuses.isLoading),
    isError: pages.isError || allStatuses.isError,
    error: pages.error ?? allStatuses.error,
    hasNextPage: pages.hasNextPage,
    isFetchingNextPage: pages.isFetchingNextPage,
    fetchNextPage: () => void pages.fetchNextPage(),
    refetch: () => {
      void pages.refetch();
      void allStatuses.refetch();
    },
    statusAvailable: lookup?.available ?? null,
    statusTruncated: statusIds?.truncated ?? false,
    statusOf: (leadId: string): ClientStatus | null => lookup?.byClient.get(leadId) ?? null,
  };
}

const ALL = "__all__";

export function LeadOwnershipFilterBar({
  filters,
  onChange,
  statusAvailable,
  owners,
  showOwnerKinds = true,
  ocultarDonoCusto = false,
}: {
  filters: LeadOwnershipFilters;
  onChange: (next: LeadOwnershipFilters) => void;
  /** false = função de status ainda não publicada; null = ainda não se sabe. */
  statusAvailable: boolean | null;
  /** Donos específicos já vistos na carteira (revenda X, franquia Y, vendedor Z). */
  owners: Array<{ id: string; kind: LeadOwnerKind; label: string }>;
  showOwnerKinds?: boolean;
  /** Vendedor: sem os filtros Dono e Centro de custo (são da gestão). */
  ocultarDonoCusto?: boolean;
}) {
  const ownerValue = filters.ownerId
    ? `id:${filters.ownerId}`
    : filters.ownerKind
      ? `kind:${filters.ownerKind}`
      : ALL;
  const active =
    filters.status ||
    filters.channel ||
    filters.ownerKind ||
    filters.ownerId ||
    filters.costCenter.trim();
  return (
    <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-[repeat(4,minmax(0,1fr))_auto] lg:items-end">
      <label className="grid gap-1 text-xs font-medium text-muted-foreground">
        Status
        <Select
          value={filters.status || ALL}
          disabled={statusAvailable === false}
          onValueChange={(value) =>
            onChange({ ...filters, status: value === ALL ? "" : (value as ClientStatus) })
          }
        >
          <SelectTrigger aria-label="Filtrar por status do cliente">
            <SelectValue
              placeholder={statusAvailable === false ? "Status em publicação" : "Todos"}
            />
          </SelectTrigger>
          <SelectContent>
            <SelectItem value={ALL}>Todos os status</SelectItem>
            {CLIENT_STATUSES.map((status) => (
              <SelectItem key={status} value={status}>
                {CLIENT_STATUS_LABEL[status]}
              </SelectItem>
            ))}
          </SelectContent>
        </Select>
      </label>
      <label className="grid gap-1 text-xs font-medium text-muted-foreground">
        Canal
        <Select
          value={filters.channel || ALL}
          onValueChange={(value) =>
            onChange({ ...filters, channel: value === ALL ? "" : (value as LeadChannel) })
          }
        >
          <SelectTrigger aria-label="Filtrar por canal de origem">
            <SelectValue />
          </SelectTrigger>
          <SelectContent>
            <SelectItem value={ALL}>Todos os canais</SelectItem>
            {LEAD_CHANNELS.map((channel) => (
              <SelectItem key={channel} value={channel}>
                {CHANNEL_LABELS[channel]}
              </SelectItem>
            ))}
          </SelectContent>
        </Select>
      </label>
      {ocultarDonoCusto ? null : (
        <label className="grid gap-1 text-xs font-medium text-muted-foreground">
          Dono
          <Select
            value={ownerValue}
            onValueChange={(value) => {
              if (value === ALL) onChange({ ...filters, ownerKind: "", ownerId: "" });
              else if (value.startsWith("kind:"))
                onChange({ ...filters, ownerKind: value.slice(5) as LeadOwnerKind, ownerId: "" });
              else onChange({ ...filters, ownerKind: "", ownerId: value.slice(3) });
            }}
          >
            <SelectTrigger aria-label="Filtrar por dono do contato">
              <SelectValue />
            </SelectTrigger>
            <SelectContent>
              <SelectItem value={ALL}>Todos os donos</SelectItem>
              {showOwnerKinds
                ? OWNER_KINDS.map((kind) => (
                    <SelectItem key={kind} value={`kind:${kind}`}>
                      {OWNER_KIND_LABELS[kind]} (todos)
                    </SelectItem>
                  ))
                : null}
              {owners.map((owner) => (
                <SelectItem key={owner.id} value={`id:${owner.id}`}>
                  {OWNER_KIND_LABELS[owner.kind]}: {owner.label}
                </SelectItem>
              ))}
            </SelectContent>
          </Select>
        </label>
      )}
      {ocultarDonoCusto ? null : (
        <label className="grid gap-1 text-xs font-medium text-muted-foreground">
          Centro de custo
          <Input
            value={filters.costCenter}
            onChange={(event) => onChange({ ...filters, costCenter: event.target.value })}
            placeholder="Ex.: ANUNCIO_META/outubro"
            aria-label="Filtrar por centro de custo"
          />
        </label>
      )}
      <Button
        type="button"
        variant="ghost"
        size="sm"
        disabled={!active}
        onClick={() => onChange(EMPTY_LEAD_OWNERSHIP_FILTERS)}
        className="justify-self-start"
      >
        Limpar filtros
      </Button>
    </div>
  );
}

/** Donos específicos distintos de uma lista, para o filtro de dono. */
export function distinctLeadOwners(rows: Array<{ attribution: LeadAttribution | null }>) {
  const owners = new Map<string, { id: string; kind: LeadOwnerKind; label: string }>();
  for (const { attribution } of rows) {
    if (!attribution?.owner_id || attribution.owner_kind === "EVA_INTERNO") continue;
    owners.set(attribution.owner_id, {
      id: attribution.owner_id,
      kind: attribution.owner_kind,
      label: attribution.owner_label || attribution.owner_id.slice(0, 8),
    });
  }
  return [...owners.values()].sort((a, b) => a.label.localeCompare(b.label, "pt-BR"));
}

export function ClientStatusBadge({
  status,
  available,
}: {
  status: ClientStatus | null;
  available: boolean | null;
}) {
  if (!status && available === false) return null;
  return <StatusPill status={status} />;
}

/** Canal, dono, comissão e centro de custo: empilha no celular, linha única no desktop. */
export function LeadOwnershipDetails({ attribution }: { attribution: LeadAttribution | null }) {
  const items = [
    { label: "Canal", value: describeChannel(attribution) },
    { label: "Dono", value: describeLeadOwner(attribution) },
    { label: "Comissão", value: describeCommission(attribution) },
    { label: "Centro de custo", value: describeCostCenter(attribution) },
  ];
  return (
    <dl className="mt-2 grid gap-x-4 gap-y-1 text-xs sm:grid-cols-2 xl:grid-cols-4">
      {items.map((item) => (
        <div key={item.label} className="flex min-w-0 gap-1">
          <dt className="shrink-0 text-muted-foreground">{item.label}:</dt>
          <dd className="truncate" title={item.value}>
            {item.value}
          </dd>
        </div>
      ))}
    </dl>
  );
}

/** Lista pronta para as telas da revenda/franquia e da gestão de revendas. */
export function LeadOwnershipPortfolio({
  empresaId,
  title,
  description,
  clientsOnly = false,
  initialFilters = EMPTY_LEAD_OWNERSHIP_FILTERS,
  showOwnerKinds = true,
  canTransferOwner = false,
}: {
  empresaId: string | null | undefined;
  title: string;
  description: string;
  clientsOnly?: boolean;
  initialFilters?: LeadOwnershipFilters;
  showOwnerKinds?: boolean;
  /** Diretoria: mostra "Trocar dono" (o banco confere a permissão). */
  canTransferOwner?: boolean;
}) {
  const [filters, setFilters] = useState(initialFilters);
  const portfolio = useLeadPortfolio({ empresaId, filters, clientsOnly });
  const owners = useMemo(() => distinctLeadOwners(portfolio.rows), [portfolio.rows]);
  const franquiaTelas = useFranquiaTelasUnificadas();
  const nomesCadastro = useNomesDeCadastro(
    portfolio.rows.map((row) => row.id),
    franquiaTelas.ativo,
  );
  return (
    <GlassCard className="overflow-hidden p-0">
      <div className="space-y-4 border-b border-border/70 px-4 py-4 sm:px-6">
        <div>
          <h2 className="font-semibold">{title}</h2>
          <p className="mt-1 text-sm text-muted-foreground">{description}</p>
        </div>
        <LeadOwnershipFilterBar
          filters={filters}
          onChange={setFilters}
          statusAvailable={portfolio.statusAvailable}
          owners={owners}
          showOwnerKinds={showOwnerKinds}
        />
        {portfolio.statusTruncated ? (
          <p className="text-xs text-muted-foreground">
            Mostrando os primeiros {STATUS_FILTER_ID_LIMIT} clientes deste status.
          </p>
        ) : null}
      </div>
      {portfolio.isError ? (
        <p role="alert" className="px-4 py-6 text-sm text-destructive sm:px-6">
          {portfolio.error instanceof Error
            ? portfolio.error.message
            : "Falha ao carregar a carteira."}
        </p>
      ) : portfolio.isLoading ? (
        <p className="px-4 py-6 text-sm text-muted-foreground sm:px-6">Carregando carteira…</p>
      ) : portfolio.rows.length === 0 ? (
        <EmptyState
          icon={UsersRound}
          title="Nada neste recorte"
          description="Ajuste os filtros ou aguarde novos contatos chegarem a esta carteira."
        />
      ) : (
        <div className="divide-y divide-border/60">
          {portfolio.rows.map((lead) => (
            <div
              key={lead.id}
              className="grid gap-3 px-4 py-4 sm:px-6 lg:grid-cols-[minmax(0,1fr)_auto] lg:items-center"
            >
              <div className="min-w-0">
                <div className="flex flex-wrap items-center gap-2">
                  <p className="truncate font-medium">
                    {nomeDeExibicaoDoLead(lead.contact_name, nomesCadastro.get(lead.id))}
                  </p>
                  <ClientStatusBadge
                    status={portfolio.statusOf(lead.id)}
                    available={portfolio.statusAvailable}
                  />
                </div>
                <LeadOwnershipDetails attribution={lead.attribution} />
              </div>
              <div className="flex flex-col gap-2 sm:flex-row sm:items-center">
                {canTransferOwner ? (
                  <LeadOwnerTransferDialog
                    empresaId={empresaId}
                    leadId={lead.id}
                    leadName={lead.contact_name}
                    attribution={lead.attribution}
                  />
                ) : null}
                <Button asChild size="sm" variant="outline" className="w-full sm:w-auto">
                  <Link to={`/crm/clientes/${lead.id}`}>
                    Abrir <ArrowUpRight className="ml-2 size-4" />
                  </Link>
                </Button>
              </div>
            </div>
          ))}
        </div>
      )}
      {portfolio.hasNextPage ? (
        <div className="border-t border-border/70 px-4 py-4 sm:px-6">
          <Button
            size="sm"
            variant="outline"
            disabled={portfolio.isFetchingNextPage}
            onClick={portfolio.fetchNextPage}
          >
            {portfolio.isFetchingNextPage ? "Carregando…" : "Carregar mais"}
          </Button>
        </div>
      ) : null}
    </GlassCard>
  );
}
