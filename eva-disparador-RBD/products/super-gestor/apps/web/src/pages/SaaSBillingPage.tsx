import { useQuery } from "@tanstack/react-query";
import { BarChart3, ReceiptText, Users } from "lucide-react";
import { Badge, Button, Card, EmptyState, Skeleton } from "../components/ui";
import { DataTable } from "../components/DataTable";
import {
  emissionStatusLabels,
  fetchSaasBillingOverview,
  formatCompetence,
  formatDate,
  formatPriceCents,
  invoiceStatusLabels,
  type SaasInvoiceLine,
  type SaasTenantSummary,
  type SaasUsageLine,
} from "../lib/saas-billing";

function TenantBilling({ tenant }: { tenant: SaasTenantSummary }) {
  return (
    <Card
      title={tenant.name}
      description={
        tenant.plan
          ? `${tenant.plan.name} · ${formatPriceCents(tenant.plan.basePriceCents)} por mês`
          : "Sem plano vinculado"
      }
      action={
        tenant.subscription ? (
          <Badge tone={tenant.subscription.status === "ACTIVE" ? "success" : "info"}>
            {tenant.subscription.status === "ACTIVE" ? "Assinatura ativa" : "Em teste"}
          </Badge>
        ) : (
          <Badge tone="warning">Sem assinatura</Badge>
        )
      }
    >
      <h4>Consumo do mês</h4>
      {tenant.usage.length === 0 ? (
        <EmptyState
          title="Sem consumo registrado neste mês"
          description="O consumo aparece aqui conforme o parceiro usa o sistema."
        />
      ) : (
        <DataTable<SaasUsageLine>
          rows={tenant.usage}
          getKey={(row) => row.metricKey}
          columns={[
            { key: "name", header: "Métrica", render: (row) => row.name },
            {
              key: "quantity",
              header: "Quantidade",
              render: (row) => `${row.quantity.toLocaleString("pt-BR")} ${row.unit}`,
            },
            {
              key: "billable",
              header: "Cobrança",
              render: (row) => (row.billable ? "Entra na fatura" : "Só acompanhamento"),
            },
          ]}
        />
      )}
      <h4>Faturas</h4>
      {tenant.invoices.length === 0 ? (
        <EmptyState
          title="Nenhuma fatura ainda"
          description="A fatura do mês é gerada depois que o preço do plano for definido."
        />
      ) : (
        <DataTable<SaasInvoiceLine>
          rows={tenant.invoices}
          getKey={(row) => row.id}
          columns={[
            {
              key: "competence",
              header: "Competência",
              render: (row) => formatCompetence(row.competence),
            },
            { key: "due", header: "Vencimento", render: (row) => formatDate(row.dueDate) },
            { key: "total", header: "Valor", render: (row) => formatPriceCents(row.totalCents) },
            {
              key: "status",
              header: "Situação",
              render: (row) => invoiceStatusLabels[row.status] ?? "Em análise",
            },
            {
              key: "emission",
              header: "Emissão",
              render: (row) => emissionStatusLabels[row.emissionStatus] ?? "Em análise",
            },
          ]}
        />
      )}
    </Card>
  );
}

export function SaaSBillingPage() {
  const query = useQuery({
    queryKey: ["saas-billing-overview"],
    queryFn: fetchSaasBillingOverview,
  });

  if (query.isLoading) {
    return (
      <div className="page-stack" aria-busy="true">
        <Skeleton className="detail-skeleton" />
      </div>
    );
  }
  if (query.error || !query.data) {
    return (
      <div className="page-stack">
        <EmptyState
          title="Não foi possível carregar a cobrança SaaS"
          description="Confira a conexão e tente de novo."
        />
        <div className="card-actions">
          <Button onClick={() => void query.refetch()}>Tentar novamente</Button>
        </div>
      </div>
    );
  }

  const overview = query.data;
  const plansWithoutPrice = overview.plans.filter((plan) => plan.basePriceCents === null).length;
  const openInvoices = overview.tenants.reduce(
    (total, tenant) =>
      total + tenant.invoices.filter((invoice) => invoice.status === "OPEN").length,
    0,
  );

  return (
    <div className="page-stack">
      <section className="metric-grid metric-grid-four">
        <article className="metric-card">
          <Users size={20} />
          <span>Parceiros</span>
          <strong>{overview.tenants.length}</strong>
          <small>{overview.scope === "PLATFORM" ? "Na plataforma" : "Sua empresa"}</small>
        </article>
        <article className="metric-card">
          <BarChart3 size={20} />
          <span>Planos sem preço</span>
          <strong>{plansWithoutPrice}</strong>
          <small>Preço definido pelo dono</small>
        </article>
        <article className="metric-card">
          <ReceiptText size={20} />
          <span>Faturas em aberto</span>
          <strong>{openInvoices}</strong>
          <small>Emitidas pela conta Asaas da Yatta</small>
        </article>
        <article className="metric-card">
          <span>Cobrança automática</span>
          <Badge tone={overview.billingEnabled ? "success" : "neutral"}>
            {overview.billingEnabled ? "Ligada" : "Desligada"}
          </Badge>
          <small>{overview.jobEnabled ? "Rotina mensal ligada" : "Rotina mensal desligada"}</small>
        </article>
      </section>
      {overview.tenants.length === 0 ? (
        <EmptyState
          title="Nenhum parceiro com cobrança SaaS"
          description="Vincule um plano ao parceiro para acompanhar o consumo e as faturas."
        />
      ) : (
        overview.tenants.map((tenant) => <TenantBilling key={tenant.tenantId} tenant={tenant} />)
      )}
    </div>
  );
}
