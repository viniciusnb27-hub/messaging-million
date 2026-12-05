import { useRef, useState } from "react";
import { CircleDollarSign, ShoppingCart } from "lucide-react";
import { useQuery } from "@tanstack/react-query";
import { ComissaoPrevistaCard, DescontosCard } from "@/components/eva/FranquiaUnidadePanels";
import { Link, useNavigate } from "react-router-dom";
import { useFranquiaTelasUnificadas } from "@/hooks/useFranquiaTelasUnificadas";
import { nomeDeExibicaoDoLead, useNomesDeCadastro } from "@/lib/eva/lead-display-name";
import { realStatusTone } from "@/lib/eva/crm-status-real";
import {
  FLAG_FUNIL_FASES,
  fetchLeadsFunilLinhas,
  type LeadFunilLinha,
} from "@/lib/eva/franquia-leads-funil";
import { hasEvaV11Flag } from "@/lib/eva/v11/runtime";
import { GlassCard, MetricCard, PageHeader, StatusBadge } from "@/components/eva";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { FranchiseShareBasisPendingNotice } from "@/components/eva/FranchiseShareBasisPendingNotice";
import { FranchiseSellerCommissionCard } from "@/components/eva/FranchiseSellerCommissionCard";
import { FranchiseShareStatementCard } from "@/components/eva/FranchiseShareStatementCard";
import { FranchiseTeamPanel } from "@/components/eva/FranchiseTeamPanel";
import { LeadOwnershipPortfolio } from "@/components/eva/LeadOwnershipPortfolio";
import {
  V11ReadModelEmpty,
  V11ReadModelError,
  V11ReadModelLoading,
} from "@/components/eva/V11ReadModelState";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import {
  agruparTabelaDePrecos,
  nomeComercialDoPlano,
  type PlanoDaTabela,
} from "@/lib/eva/franquia-telas";
import { formatMoneyCents } from "@/lib/eva/v11/format";
import { companyPriceRows } from "@/lib/eva/lives-counter";
import { fetchCompanyPriceTable } from "@/lib/eva/seller-proposal-client";
import {
  describeRevendaError,
  useReassignRevendaLead,
  useRevendaWorkspace,
  type RevendaWorkspace,
} from "@/lib/eva/revenda-client";
import {
  LEAD_STATUS_LABELS,
  currentPeriodMonth,
  isReassignableLeadStatus,
} from "@/lib/eva/revenda-share-view";

export type FranquiaRevendaTab = "leads" | "customers" | "team" | "sell" | "commission";

const TAB_TITLES: Record<FranquiaRevendaTab, { title: string; description: string }> = {
  leads: {
    title: "Leads",
    description: "Leads que entraram pela fila comercial desta franquia.",
  },
  customers: {
    title: "Clientes",
    description: "Clientes com contrato atribuído a esta franquia.",
  },
  team: { title: "Equipe", description: "Vendedores vinculados ao time desta franquia." },
  sell: {
    title: "Vender",
    description:
      "Planos MobiMedical aprovados. O vendedor monta a proposta e pode mandar o link de pagamento pelo card do lead; o cliente aceita e paga no portal.",
  },
  commission: {
    title: "Comissão",
    description: "Participação da franquia e prévia de comissão dos vendedores.",
  },
};

export default function FranquiaRevendaV11Page({ tab }: { tab: FranquiaRevendaTab }) {
  const runtime = useEvaV11Runtime();
  const empresaId = runtime.data?.empresaId ?? null;
  const unitId = runtime.data?.primaryBusinessUnitId ?? null;
  const workspace = useRevendaWorkspace(unitId ? empresaId : null, unitId);
  const telas = useFranquiaTelasUnificadas();

  if (runtime.isLoading || workspace.isLoading) return <V11ReadModelLoading />;
  // A failed account lookup is not the same as "no franchise linked".
  if (runtime.isError) {
    return (
      <V11ReadModelError
        message={runtime.error instanceof Error ? runtime.error.message : undefined}
        onRetry={() => void runtime.refetch()}
      />
    );
  }
  if (!unitId) {
    return (
      <V11ReadModelEmpty description="Nenhuma franquia está vinculada a este usuário. A EVA não tenta inferir uma franquia sem vínculo explícito." />
    );
  }
  if (workspace.isError || !workspace.data) {
    return (
      <V11ReadModelError
        message={workspace.error instanceof Error ? workspace.error.message : undefined}
        onRetry={() => void workspace.refetch()}
      />
    );
  }

  const data = workspace.data;
  const heading =
    tab === "sell" && telas.ativo
      ? {
          title: "Tabela de preços",
          description: "Planos MobiMedical aprovados, só para consulta. Os preços vêm do produto.",
        }
      : TAB_TITLES[tab];
  return (
    <div className="space-y-6 pb-8">
      <PageHeader
        eyebrow={data.unit.name}
        title={heading.title}
        description={heading.description}
        meta={[{ label: "Unidade", value: data.unit.code, tone: "info" }]}
        actions={
          <StatusBadge tone={data.unit.salesReady ? "success" : "warning"}>
            {data.unit.salesReady ? "Liberada para vender" : "Aguardando liberação de vendas"}
          </StatusBadge>
        }
      />
      {tab === "leads" ? (
        <LeadsPanel
          data={data}
          empresaId={empresaId}
          funilAtivo={hasEvaV11Flag(runtime.data, FLAG_FUNIL_FASES)}
          nomesCadastro={telas.ativo}
        />
      ) : null}
      {tab === "customers" ? <CustomersPanel data={data} /> : null}
      {tab === "leads" || tab === "customers" ? (
        <LeadOwnershipPortfolio
          key={tab}
          empresaId={empresaId}
          clientsOnly={tab === "customers"}
          showOwnerKinds={false}
          title={tab === "customers" ? "Status dos clientes" : "Origem e dono dos leads"}
          description="Só os leads e clientes desta unidade. Canal de origem, dono, comissão, centro de custo e status de cada um."
        />
      ) : null}
      {tab === "team" ? <FranchiseTeamPanel data={data} empresaId={empresaId} /> : null}
      {tab === "sell" ? (
        telas.ativo ? (
          <TabelaDePrecosPanel data={data} empresaId={empresaId} />
        ) : (
          <SellPanel data={data} />
        )
      ) : null}
      {tab === "commission" ? <CommissionPanel data={data} empresaId={empresaId} /> : null}
    </div>
  );
}

const ALL_SELLERS = "__all__";
const NO_SELLER = "__none__";

const TOM_SELO: Record<
  ReturnType<typeof realStatusTone>,
  "success" | "warning" | "danger" | "info" | "neutral"
> = {
  success: "success",
  warning: "warning",
  danger: "danger",
  info: "info",
  muted: "neutral",
};

/** Etapa nova do funil, selo de status real e a marca "Com vendedor"; nunca o status antigo. */
function LeadFunilBadges({ linha }: { linha: LeadFunilLinha | null }) {
  const etapa = linha?.funil?.etapa ?? null;
  const selo = linha?.status ?? null;
  if (!etapa && !selo) return <StatusBadge tone="neutral">Sem etapa</StatusBadge>;
  return (
    <>
      {etapa ? (
        <StatusBadge tone="info">
          {linha?.funil?.fase ? `${linha.funil.fase} · ${etapa}` : etapa}
        </StatusBadge>
      ) : null}
      {selo ? (
        <StatusBadge tone={TOM_SELO[realStatusTone(selo.key)]}>{selo.label}</StatusBadge>
      ) : null}
      {linha?.funil?.comVendedor ? <StatusBadge tone="neutral">Com vendedor</StatusBadge> : null}
    </>
  );
}

function LeadsPanel({
  data,
  empresaId,
  funilAtivo,
  nomesCadastro: usarNomesCadastro,
}: {
  data: RevendaWorkspace;
  empresaId: string | null;
  funilAtivo: boolean;
  nomesCadastro: boolean;
}) {
  const navigate = useNavigate();
  const nomesCadastro = useNomesDeCadastro(
    data.leads.map((lead) => lead.id),
    usarNomesCadastro,
  );
  const leadIds = data.leads.map((lead) => lead.id);
  const funil = useQuery({
    queryKey: ["franquia-leads-funil", empresaId, leadIds],
    enabled: funilAtivo && Boolean(empresaId) && leadIds.length > 0,
    staleTime: 30_000,
    queryFn: () => fetchLeadsFunilLinhas(empresaId as string, leadIds),
  });
  const sellers = new Map(data.sellers.map((seller) => [seller.userId, seller.name]));
  const activeSellers = data.sellers.filter((seller) => seller.active);
  const [filter, setFilter] = useState(ALL_SELLERS);
  const leads = data.leads.filter((lead) =>
    filter === ALL_SELLERS
      ? true
      : filter === NO_SELLER
        ? !lead.sellerUserId
        : lead.sellerUserId === filter,
  );
  return (
    <GlassCard className="overflow-hidden p-0">
      <div className="flex flex-wrap items-center justify-between gap-3 border-b border-border/70 px-5 py-4 sm:px-6">
        <div>
          <h2 className="font-semibold">Leads da franquia</h2>
          <p className="mt-1 text-sm text-muted-foreground">
            Troque o responsável de um lead em andamento. Só aparecem vendedores ativos da equipe.
          </p>
        </div>
        <Select value={filter} onValueChange={setFilter}>
          <SelectTrigger className="w-full sm:w-64" aria-label="Filtrar leads por vendedor">
            <SelectValue />
          </SelectTrigger>
          <SelectContent>
            <SelectItem value={ALL_SELLERS}>Todos os vendedores</SelectItem>
            <SelectItem value={NO_SELLER}>Sem responsável</SelectItem>
            {data.sellers.map((seller) => (
              <SelectItem key={seller.userId} value={seller.userId}>
                {seller.name}
              </SelectItem>
            ))}
          </SelectContent>
        </Select>
      </div>
      {leads.length ? (
        <div className="divide-y divide-border/60">
          {leads.map((lead) => (
            <div
              key={lead.id}
              className="flex cursor-pointer flex-wrap items-center justify-between gap-3 px-5 py-4 hover:bg-muted/40 sm:px-6"
              data-testid="franquia-lead-linha"
              onClick={(event) => {
                if (
                  (event.target as HTMLElement).closest(
                    "button,a,select,[role=combobox],[role=listbox]",
                  )
                ) {
                  return;
                }
                navigate(`/crm/clientes/${lead.id}`);
              }}
            >
              <div className="min-w-0">
                <Link
                  to={`/crm/clientes/${lead.id}`}
                  className="block truncate font-medium hover:underline"
                >
                  {nomeDeExibicaoDoLead(lead.name, nomesCadastro.get(lead.id))}
                </Link>
                <p className="mt-1 text-sm text-muted-foreground">
                  {lead.sellerUserId
                    ? sellers.get(lead.sellerUserId) || "Responsável não identificado"
                    : "Sem responsável atribuído"}
                </p>
              </div>
              <div className="flex flex-wrap items-center gap-2">
                {funilAtivo ? (
                  <LeadFunilBadges linha={funil.data?.linhas.get(lead.id) ?? null} />
                ) : (
                  <StatusBadge tone="info">
                    {LEAD_STATUS_LABELS[lead.status] ?? (lead.status || "Sem status")}
                  </StatusBadge>
                )}
                {isReassignableLeadStatus(lead.status) && activeSellers.length ? (
                  <ReassignLeadControl
                    empresaId={empresaId}
                    businessUnitId={data.unit.id}
                    leadId={lead.id}
                    currentSellerUserId={lead.sellerUserId}
                    sellers={activeSellers}
                  />
                ) : null}
              </div>
            </div>
          ))}
        </div>
      ) : (
        <p className="px-5 py-7 text-sm text-muted-foreground">
          {data.leads.length
            ? "Nenhum lead com este filtro."
            : "Ainda não há leads na fila desta franquia."}
        </p>
      )}
    </GlassCard>
  );
}

function ReassignLeadControl({
  empresaId,
  businessUnitId,
  leadId,
  currentSellerUserId,
  sellers,
}: {
  empresaId: string | null;
  businessUnitId: string;
  leadId: string;
  currentSellerUserId: string | null;
  sellers: RevendaWorkspace["sellers"];
}) {
  const reassign = useReassignRevendaLead();
  const attempt = useRef<{ sellerUserId: string; key: string } | null>(null);
  const [error, setError] = useState<string | null>(null);
  const options = sellers.filter((seller) => seller.userId !== currentSellerUserId);
  if (!options.length) return null;

  async function move(sellerUserId: string) {
    if (!empresaId) return;
    setError(null);
    if (attempt.current?.sellerUserId !== sellerUserId) {
      attempt.current = { sellerUserId, key: crypto.randomUUID() };
    }
    try {
      await reassign.mutateAsync({
        empresaId,
        businessUnitId,
        leadId,
        sellerUserId,
        reason: "Gestão da franquia redistribuiu o lead",
        idempotencyKey: attempt.current.key,
      });
      attempt.current = null;
    } catch (cause) {
      setError(describeRevendaError(cause));
    }
  }

  return (
    <div className="flex flex-col items-end gap-1">
      <Select value="" onValueChange={(value) => void move(value)} disabled={reassign.isPending}>
        <SelectTrigger className="h-9 w-48" aria-label="Passar o lead para outro vendedor">
          <SelectValue placeholder="Passar para…" />
        </SelectTrigger>
        <SelectContent>
          {options.map((seller) => (
            <SelectItem key={seller.userId} value={seller.userId}>
              {seller.name}
            </SelectItem>
          ))}
        </SelectContent>
      </Select>
      {error ? (
        <p role="alert" className="max-w-48 text-right text-xs text-destructive">
          {error}
        </p>
      ) : null}
    </div>
  );
}

function CustomersPanel({ data }: { data: RevendaWorkspace }) {
  return (
    <ReadOnlyList
      empty="Ainda não há clientes com contrato desta franquia."
      rows={data.customers.map((customer) => ({
        id: customer.id,
        title: customer.name,
        detail: `${customer.activeContracts} contrato(s) ativo(s)`,
        status: customer.activeContracts > 0 ? "Ativo" : "Sem contrato ativo",
      }))}
    />
  );
}

function PrecoCard({ plan }: { plan: PlanoDaTabela }) {
  return (
    <div
      className="rounded-xl border border-border/70 bg-card p-4"
      data-testid="franquia-preco-card"
    >
      <p className="text-sm font-medium">{nomeComercialDoPlano(plan.planCode)}</p>
      <p className="mt-1 text-xl font-semibold tabular-nums">
        {formatMoneyCents(plan.amountCents)}
      </p>
      <p className="mt-1 text-xs text-muted-foreground">
        {plan.totalLives} {plan.totalLives === 1 ? "vida" : "vidas"} · mensal
      </p>
    </div>
  );
}

/** Tabela de preços só para consulta (flag eva.franquia_telas_unificadas): sem ação nos cartões. */
function TabelaDePrecosPanel({
  data,
  empresaId,
}: {
  data: RevendaWorkspace;
  empresaId: string | null;
}) {
  const grupos = agruparTabelaDePrecos(data.plans);
  // Empresa: a tabela da proposta que o C-level edita (servidor), não o catálogo COMPANY_1..4.
  const empresaTabela = useQuery({
    queryKey: ["sales-proposal-company-price-table", empresaId],
    enabled: Boolean(empresaId),
    staleTime: 60_000,
    queryFn: () => fetchCompanyPriceTable(empresaId as string),
  });
  const linhasEmpresa = empresaTabela.data
    ? companyPriceRows(empresaTabela.data.bands, empresaTabela.data.maxLives)
    : [];
  return (
    <div className="space-y-4">
      <section aria-label="Pessoa física" className="space-y-2">
        <h2 className="font-semibold">Pessoa física</h2>
        {grupos.pessoaFisica.length ? (
          <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
            {grupos.pessoaFisica.map((plan) => (
              <PrecoCard key={plan.planCode} plan={plan} />
            ))}
          </div>
        ) : (
          <p className="text-sm text-muted-foreground">Nenhum plano aprovado neste bloco.</p>
        )}
      </section>
      <section aria-label="Empresa" className="space-y-2">
        <h2 className="font-semibold">Empresa</h2>
        {empresaTabela.isLoading ? (
          <p role="status" className="text-sm text-muted-foreground">
            Carregando a tabela da Empresa…
          </p>
        ) : !empresaTabela.data?.enabled ? (
          // Flag eva.proposta_empresa_preco_faixa desligada: o catálogo de hoje (COMPANY_1..4).
          grupos.empresa.length ? (
            <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
              {grupos.empresa.map((plan) => (
                <PrecoCard key={plan.planCode} plan={plan} />
              ))}
            </div>
          ) : (
            <p className="text-sm text-muted-foreground">Nenhum plano aprovado neste bloco.</p>
          )
        ) : linhasEmpresa.length ? (
          <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
            {linhasEmpresa.map((linha) => (
              <div
                key={linha.key}
                className="rounded-xl border border-border/70 bg-card p-4"
                data-testid="franquia-preco-empresa"
              >
                <p className="text-sm font-medium">Empresa {linha.label}</p>
                <p className="mt-1 text-xl font-semibold tabular-nums">
                  {formatMoneyCents(linha.amountCents)}
                </p>
                <p className="mt-1 text-xs text-muted-foreground">{linha.detail}</p>
              </div>
            ))}
          </div>
        ) : (
          <p className="text-sm text-muted-foreground">Tabela da Empresa ainda não cadastrada.</p>
        )}
      </section>
      <GlassCard className="space-y-3 p-5 sm:p-6">
        <h2 className="font-semibold">Como vender</h2>
        <ol className="list-decimal space-y-2 pl-5 text-sm leading-6 text-muted-foreground">
          <li>A EVA atende o lead e passa para você pelo rodízio.</li>
          <li>Você abre o card do lead.</li>
          <li>Manda o link de pagamento pelo card, ou o cliente paga no portal.</li>
        </ol>
      </GlassCard>
    </div>
  );
}

function SellPanel({ data }: { data: RevendaWorkspace }) {
  return (
    <div className="space-y-4">
      {!data.unit.salesReady ? (
        <p
          role="status"
          className="rounded-xl border border-warning/30 bg-warning/10 p-4 text-sm leading-6"
        >
          Esta franquia ainda não foi liberada pela gestão para vender. Enquanto isso, nenhum
          contrato pode ser atribuído a ela.
        </p>
      ) : null}
      <section className="grid gap-4 md:grid-cols-3" aria-label="Planos MobiMedical aprovados">
        {data.plans.length ? (
          data.plans.map((plan) => (
            <MetricCard
              key={plan.planCode}
              label={`Plano ${nomeComercialDoPlano(plan.planCode)}`}
              value={formatMoneyCents(plan.amountCents)}
              helper={`${plan.totalLives} vida(s) · mensal`}
              icon={ShoppingCart}
              tone="info"
            />
          ))
        ) : (
          <p className="text-sm text-muted-foreground md:col-span-3">
            Nenhum plano MobiMedical aprovado está disponível nesta empresa.
          </p>
        )}
      </section>
      <GlassCard className="space-y-3 p-5 sm:p-6">
        <h2 className="font-semibold">Como vender</h2>
        <ol className="list-decimal space-y-2 pl-5 text-sm leading-6 text-muted-foreground">
          <li>
            A EVA atende todo lead e fecha sozinha o que conseguir. Quando não consegue (5 vidas ou
            mais, cliente pede uma pessoa, impasse), ela passa o lead, em rodízio, para um vendedor
            ativo desta franquia.
          </li>
          <li>
            Lead próprio: o vendedor cadastra o lead no CRM em nome dele, e ele entra na fila desta
            franquia sozinho. A gestão pode passar um lead para outro vendedor na aba Leads.
          </li>
          <li>
            No lead, o vendedor monta a proposta (plano e número de vidas) e, na etapa Aguardando
            pagamento, manda o link de pagamento pelo botão "Mandar link de pagamento" do card. O
            envio só sai para número com WhatsApp validado; o cliente aceita e paga no portal do
            paciente, na aba Financeiro.
          </li>
          <li>
            O contrato fica marcado com esta franquia pelo servidor, a partir da fila do lead. A
            participação e a comissão dos vendedores aparecem em Comissão e Financeiro.
          </li>
        </ol>
        <Link
          to="/crm"
          className="inline-flex rounded-lg border border-border px-3 py-2 text-sm font-medium hover:bg-muted"
        >
          Abrir CRM
        </Link>
      </GlassCard>
    </div>
  );
}

function CommissionPanel({
  data,
  empresaId,
}: {
  data: RevendaWorkspace;
  empresaId: string | null;
}) {
  const periodMonth = currentPeriodMonth();
  const sellersById = new Map(data.sellers.map((seller) => [seller.userId, seller.name]));
  return (
    <div className="space-y-4">
      <GlassCard className="p-5 sm:p-6">
        <div className="flex items-start gap-3">
          <CircleDollarSign className="mt-0.5 size-5 shrink-0 text-primary" aria-hidden="true" />
          <div>
            <h2 className="font-semibold">Participação da franquia (30% do lucro)</h2>
            <p className="mt-1 text-sm leading-6 text-muted-foreground">
              30% × (valor recebido − impostos − custo LSX por vida), pago pela Yatta à franquia. O
              mínimo mensal da LSX é custo da MobiMedical e nunca sai dos 30%. A comissão dos
              vendedores é paga pela franquia.
            </p>
          </div>
        </div>
      </GlassCard>
      {data.shareBasisStatus !== "verified" ? <FranchiseShareBasisPendingNotice /> : null}
      <FranchiseShareStatementCard
        empresaId={empresaId}
        businessUnitId={data.unit.id}
        periodMonth={periodMonth}
        sellerNames={sellersById}
        showLines={false}
      />
      <FranchiseSellerCommissionCard
        empresaId={empresaId}
        businessUnitId={data.unit.id}
        periodMonth={periodMonth}
      />
      <ComissaoPrevistaCard empresaId={empresaId} unitId={data.unit.id} />
      <DescontosCard
        empresaId={empresaId}
        unitId={data.unit.id}
        leads={data.leads.map((lead) => ({ id: lead.id, name: lead.name }))}
        podeDecidir
      />
    </div>
  );
}

function ReadOnlyList({
  empty,
  rows,
}: {
  empty: string;
  rows: Array<{ id: string; title: string; detail: string; status: string }>;
}) {
  return (
    <GlassCard className="overflow-hidden p-0">
      {rows.length ? (
        <div className="divide-y divide-border/60">
          {rows.map((row) => (
            <div
              key={row.id}
              className="flex flex-wrap items-center justify-between gap-3 px-5 py-4"
            >
              <div className="min-w-0">
                <p className="truncate font-medium">{row.title}</p>
                <p className="mt-1 text-sm text-muted-foreground">{row.detail}</p>
              </div>
              <StatusBadge tone="info">{row.status || "Sem status"}</StatusBadge>
            </div>
          ))}
        </div>
      ) : (
        <p className="px-5 py-7 text-sm text-muted-foreground">{empty}</p>
      )}
    </GlassCard>
  );
}
