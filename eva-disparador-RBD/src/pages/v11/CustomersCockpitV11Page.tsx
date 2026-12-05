import { useMemo, useState } from "react";
import { ArrowUpRight, CircleDollarSign, Search, UsersRound } from "lucide-react";
import { Link } from "react-router-dom";
import { useQuery } from "@tanstack/react-query";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import {
  EmptyState,
  GlassCard,
  PageHeader,
  PreservedToolsPanel,
  StatusBadge,
} from "@/components/eva";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { supabase } from "@/integrations/supabase/client";
import { clinicCourtesyBadges, fetchClinicCourtesyClients } from "@/lib/eva/clinic-courtesy";
import { customerCockpitScope } from "@/lib/eva/customer-cockpit-query";
import { CLIENT_STATUS_LABEL } from "@/components/eva/ds/client-status";
import { LeadOwnerTransferDialog } from "@/components/eva/LeadOwnerTransferDialog";
import { NovaVendaButton } from "@/components/eva/NovaVendaDialog";
import {
  ClientStatusBadge,
  LeadOwnershipDetails,
  LeadOwnershipFilterBar,
  distinctLeadOwners,
  LeadOwnershipPortfolio,
  useLeadPortfolio,
} from "@/components/eva/LeadOwnershipPortfolio";
import { nomeDeExibicaoDoLead, useNomesDeCadastro } from "@/lib/eva/lead-display-name";
import { useFranquiaTelasUnificadas } from "@/hooks/useFranquiaTelasUnificadas";
import {
  CHANNEL_LABELS,
  EMPTY_LEAD_OWNERSHIP_FILTERS,
  describeLeadOwner,
} from "@/lib/eva/lead-ownership";

const client = supabase as unknown as { from(name: string): { select(columns: string): any } };

type ManualSale = {
  id: string;
  customer_name: string;
  product_name: string;
  gross_amount: number;
  status: "pending_validation" | "approved" | "rejected" | "cancelled";
  notes: string;
  created_at: string;
};

function statusTone(status: string) {
  if (["sold", "paid", "returned"].includes(status)) return "success" as const;
  if (["lost", "blocked"].includes(status)) return "danger" as const;
  if (["qualified", "contacted", "responded"].includes(status)) return "info" as const;
  return "neutral" as const;
}

export default function CustomersCockpitV11Page() {
  const runtime = useEvaV11Runtime();
  const franquiaTelas = useFranquiaTelasUnificadas();
  const empresaId = runtime.data?.empresaId;
  const [query, setQuery] = useState("");
  const scope = customerCockpitScope(runtime.data ?? null);
  const [filters, setFilters] = useState(EMPTY_LEAD_OWNERSHIP_FILTERS);
  // Repasse é da Diretoria; o banco confere de novo (C-Level ou admin da empresa).
  const canTransferOwner =
    runtime.data?.ownerCLevel === true || (runtime.data?.roles ?? []).includes("admin");
  const leadPages = useLeadPortfolio({
    empresaId,
    ownOnlyUserId: scope.ownOnly ? scope.userId : null,
    filters,
  });
  const leads = {
    data: leadPages.rows,
    isError: leadPages.isError,
    isLoading: leadPages.isLoading,
    error: leadPages.error,
  };
  const owners = useMemo(() => distinctLeadOwners(leadPages.rows), [leadPages.rows]);
  const nomesCadastro = useNomesDeCadastro(
    leadPages.rows.map((row) => row.id),
    franquiaTelas.ativo,
  );
  // MobiMedical finance badge (C-Level only): "Cortesia até DD/MM" apart from
  // "Pagante". Anyone else gets no badge; a failure never hides the list.
  const leadIds = (leads.data ?? []).map((lead) => lead.id);
  const courtesy = useQuery({
    queryKey: ["eva-customer-cockpit-courtesy", empresaId, leadIds.join(",")],
    enabled: Boolean(empresaId) && leadIds.length > 0,
    staleTime: 15_000,
    retry: false,
    queryFn: async () => {
      try {
        return await fetchClinicCourtesyClients(empresaId as string, leadIds);
      } catch {
        return null;
      }
    },
  });
  const sales = useQuery({
    queryKey: ["eva-customer-cockpit-sales", empresaId],
    enabled: Boolean(empresaId),
    staleTime: 15_000,
    queryFn: async () => {
      const request = client
        .from("crm_manual_sales")
        .select("id,customer_name,product_name,gross_amount,status,notes,created_at")
        .eq("empresa_id", empresaId)
        .order("created_at", { ascending: false })
        .limit(20);
      const { data, error } = await request;
      if (error) throw new Error(error.message ?? "Não foi possível carregar as vendas.");
      return (data ?? []) as ManualSale[];
    },
  });
  const filtered = useMemo(() => {
    const needle = query.trim().toLocaleLowerCase("pt-BR");
    if (!needle) return leads.data ?? [];
    return (leads.data ?? []).filter((lead) => {
      const clientStatus = leadPages.statusOf(lead.id);
      return [
        lead.contact_name,
        lead.contact_number ?? "",
        lead.primary_email ?? "",
        lead.lifecycle_status,
        lead.attribution ? CHANNEL_LABELS[lead.attribution.channel] : "",
        describeLeadOwner(lead.attribution),
        lead.attribution?.cost_center_code ?? "",
        clientStatus ? CLIENT_STATUS_LABEL[clientStatus] : "",
        ...clinicCourtesyBadges(courtesy.data?.get(lead.id)).map((badge) => badge.label),
      ].some((value) => value.toLocaleLowerCase("pt-BR").includes(needle));
    });
  }, [leads.data, query, courtesy.data, leadPages]);

  return (
    <div className="space-y-6 pb-10">
      <PageHeader
        eyebrow="Clientes e vendas"
        title="Clientes"
        description="Carteira única do CRM. Abra cada cliente para acompanhar sua visão completa, sem sair desta área."
        actions={<NovaVendaButton />}
        meta={[
          {
            label: "Carteira",
            value: leads.isError
              ? "—"
              : `${leads.data?.length ?? 0}${leadPages.hasNextPage ? "+" : ""}`,
            tone: "neutral",
          },
          { label: "Vendas", value: String(sales.data?.length ?? 0), tone: "info" },
          { label: "Fonte", value: "CRM da EVA", tone: "success" },
        ]}
      />
      <GlassCard className="space-y-4 p-4 sm:p-5">
        <div className="relative max-w-xl">
          <Search className="pointer-events-none absolute left-3 top-1/2 size-4 -translate-y-1/2 text-muted-foreground" />
          <Input
            value={query}
            onChange={(event) => setQuery(event.target.value)}
            placeholder="Buscar cliente, telefone, e-mail ou status"
            aria-label="Buscar cliente"
            className="pl-9"
          />
        </div>
        <LeadOwnershipFilterBar
          filters={filters}
          onChange={setFilters}
          statusAvailable={leadPages.statusAvailable}
          owners={owners}
          ocultarDonoCusto={franquiaTelas.vendedor}
        />
        {leadPages.statusTruncated ? (
          <p className="text-xs text-muted-foreground">
            Mostrando os primeiros 500 clientes deste status.
          </p>
        ) : null}
      </GlassCard>
      {runtime.data?.ownerCLevel === true ? (
        <p className="text-sm text-muted-foreground">
          Degustação e cortesia agora são editadas em{" "}
          <Link
            to="/produtos?produto=mobimedical"
            className="font-medium text-primary underline-offset-4 hover:underline"
          >
            Produtos, MobiMedical
          </Link>
          .
        </p>
      ) : null}
      {leads.isError ? (
        <GlassCard className="p-5 text-sm text-destructive">
          {leads.error instanceof Error ? leads.error.message : "Falha ao carregar a carteira."}
        </GlassCard>
      ) : null}
      {sales.isError ? (
        <GlassCard className="p-5 text-sm text-destructive">
          {sales.error instanceof Error ? sales.error.message : "Falha ao carregar as vendas."}
        </GlassCard>
      ) : null}
      {!leads.isLoading && filtered.length === 0 ? (
        <EmptyState
          icon={UsersRound}
          title="Nenhum cliente neste recorte"
          description="Quando um cliente for cadastrado ou atribuído a você no CRM, ele aparece aqui automaticamente."
        />
      ) : (
        <GlassCard className="overflow-hidden p-0">
          <div className="border-b border-border/70 px-5 py-4">
            <h2 className="font-semibold">Carteira autorizada</h2>
            <p className="mt-1 text-xs text-muted-foreground">
              Cada pessoa vê só os clientes da sua carteira ou equipe.
            </p>
          </div>
          <div className="divide-y divide-border/60">
            {filtered.map((lead) => (
              <div
                key={lead.id}
                className="grid gap-4 px-5 py-4 lg:grid-cols-[minmax(0,1fr)_auto] lg:items-center"
              >
                <div className="min-w-0">
                  <div className="flex flex-wrap items-center gap-2">
                    <p className="truncate font-medium">
                      {nomeDeExibicaoDoLead(lead.contact_name, nomesCadastro.get(lead.id))}
                    </p>
                    <ClientStatusBadge
                      status={leadPages.statusOf(lead.id)}
                      available={leadPages.statusAvailable}
                    />
                    <StatusBadge tone={statusTone(lead.lifecycle_status)}>
                      {lead.lifecycle_status}
                    </StatusBadge>
                    {clinicCourtesyBadges(courtesy.data?.get(lead.id)).map((badge) => (
                      <StatusBadge key={badge.label} tone={badge.tone}>
                        {badge.label}
                      </StatusBadge>
                    ))}
                  </div>
                  <div className="mt-1 flex flex-wrap gap-x-4 gap-y-1 text-xs text-muted-foreground">
                    {lead.contact_number ? <span>{lead.contact_number}</span> : null}
                    {lead.primary_email ? <span>{lead.primary_email}</span> : null}
                    {lead.next_action_at ? (
                      <span>
                        Próxima ação {new Date(lead.next_action_at).toLocaleString("pt-BR")}
                      </span>
                    ) : (
                      <span>Sem próxima ação</span>
                    )}
                  </div>
                  <LeadOwnershipDetails attribution={lead.attribution} />
                </div>
                <div className="flex flex-col gap-2 sm:flex-row sm:flex-wrap sm:items-center">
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
                      Abrir visão 360 <ArrowUpRight className="ml-2 size-4" />
                    </Link>
                  </Button>
                </div>
              </div>
            ))}
          </div>
          {leadPages.hasNextPage ? (
            <div className="border-t border-border/70 px-5 py-4">
              <Button
                size="sm"
                variant="outline"
                disabled={leadPages.isFetchingNextPage}
                onClick={leadPages.fetchNextPage}
              >
                {leadPages.isFetchingNextPage ? "Carregando…" : "Carregar mais clientes"}
              </Button>
            </div>
          ) : null}
        </GlassCard>
      )}
      {franquiaTelas.vendedor ? null : (
        <GlassCard className="overflow-hidden p-0">
          <div className="flex flex-wrap items-start justify-between gap-3 border-b border-border/70 px-5 py-4">
            <div>
              <h2 className="flex items-center gap-2 font-semibold">
                <CircleDollarSign className="size-4 text-primary" aria-hidden="true" />
                Vendas em validação
              </h2>
              <p className="mt-1 text-xs text-muted-foreground">
                Fonte CRM. Esta visão informa o Crescimento; ela não aprova, cobra nem dispara
                ações.
              </p>
            </div>
          </div>
          {sales.isLoading ? (
            <p className="px-5 py-6 text-sm text-muted-foreground">
              Carregando vendas autorizadas…
            </p>
          ) : sales.data?.length ? (
            <div className="divide-y divide-border/60">
              {sales.data.map((sale) => (
                <div
                  key={sale.id}
                  className="grid gap-3 px-5 py-4 sm:grid-cols-[minmax(0,1fr)_auto] sm:items-center"
                >
                  <div className="min-w-0">
                    <div className="flex flex-wrap items-center gap-2">
                      <p className="font-medium">{sale.customer_name}</p>
                      <StatusBadge
                        tone={
                          sale.status === "approved"
                            ? "success"
                            : sale.status === "rejected" || sale.status === "cancelled"
                              ? "danger"
                              : "warning"
                        }
                      >
                        {sale.status === "pending_validation" ? "aguarda validação" : sale.status}
                      </StatusBadge>
                    </div>
                    <p className="mt-1 text-xs text-muted-foreground">
                      {sale.product_name} · registrado em{" "}
                      {new Date(sale.created_at).toLocaleDateString("pt-BR")}
                    </p>
                  </div>
                  <p className="text-sm font-semibold tabular-nums">
                    {Number(sale.gross_amount).toLocaleString("pt-BR", {
                      style: "currency",
                      currency: "BRL",
                    })}
                  </p>
                </div>
              ))}
            </div>
          ) : (
            <p className="px-5 py-6 text-sm text-muted-foreground">
              Nenhuma venda manual neste recorte.
            </p>
          )}
        </GlassCard>
      )}
      {franquiaTelas.ativo && !franquiaTelas.vendedor ? (
        <LeadOwnershipPortfolio
          empresaId={empresaId ?? null}
          clientsOnly
          showOwnerKinds={false}
          title="Status dos clientes"
          description="Só os clientes desta unidade. Canal de origem, dono, comissão, centro de custo e status de cada um."
        />
      ) : null}
      <PreservedToolsPanel
        hub="customers"
        compact
        excludePaths={[
          "/crm",
          "/campaigns",
          "/crm/meu-dia",
          "/crm/propostas",
          "/crm/parceiros",
          "/crm/aquisicao",
          "/crm/configuracoes",
        ]}
      />
    </div>
  );
}
