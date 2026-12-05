import { CircleAlert, RefreshCcw } from "lucide-react";
import { DataTable } from "../components/DataTable";
import { Button, Card, EmptyState, Skeleton } from "../components/ui";
import { useInvoices } from "../data/platform-data";
import { useAssetReceivables } from "../data/assets-platform-data";
import { useTenantRuntime } from "../config/TenantRuntime";
import { installmentStatusLabel, paymentMethodLabel } from "../lib/status-labels";
import { StatusBadge } from "../components/StatusBadge";
import { PortfolioFinance } from "../components/portfolio/PortfolioFinance";
import { usePortfolioScope } from "../data/portfolio-data";
import { tenantHasVehicles, withoutVehicleReceivables } from "../lib/vehicle-content-guard";

/**
 * Financeiro: recebíveis da carteira e gateway escolhido por padrão; faturas de
 * benefícios só na Cruzeiro do Sul (CRUZEIRO_LIFE), com funeral ou telemedicina.
 */
export function FinancePage() {
  const scope = usePortfolioScope();
  if (scope.profile === "FUNERAL") return <BenefitFinancePage />;
  return <PortfolioFinance scope={scope} />;
}

function BenefitFinancePage() {
  const { hasModule } = useTenantRuntime();
  const assetVertical = hasModule("assets");
  const invoiceQuery = useInvoices();
  const receivableQuery = useAssetReceivables();
  const hasVehicles = tenantHasVehicles(hasModule);
  const receivables = hasVehicles
    ? (receivableQuery.data ?? [])
    : withoutVehicleReceivables(receivableQuery.data ?? []);

  const pendingProviderNotice = (
    <aside className="notice" aria-label="Status da integração financeira">
      <CircleAlert size={19} aria-hidden="true" />
      <div>
        <strong>Integração financeira pendente</strong>
        <p>
          Esta é uma visão de homologação. Cobranças, quitações, Pix, boletos e reconciliações
          continuam indisponíveis até a integração ser homologada.
        </p>
      </div>
    </aside>
  );
  return (
    <div className="page-stack">
      {pendingProviderNotice}
      <Card
        title="Faturas e cobranças"
        description="Visão de homologação preparada para a futura conciliação financeira."
        action={
          <Button
            variant="secondary"
            disabled
            title="Disponível após a homologação da integração financeira"
          >
            <RefreshCcw size={16} /> Reconciliar
          </Button>
        }
      >
        {invoiceQuery.isLoading && (
          <div role="status" aria-label="Carregando faturas">
            <Skeleton className="table-skeleton" />
          </div>
        )}
        {invoiceQuery.error && (
          <EmptyState
            title="Falha ao carregar financeiro"
            description={invoiceQuery.error.message}
          />
        )}
        {!invoiceQuery.isLoading &&
          !invoiceQuery.error &&
          (invoiceQuery.data ?? []).length === 0 && (
            <EmptyState
              title="Nenhuma fatura cadastrada"
              description="As faturas aparecerão aqui quando existirem."
            />
          )}
        {!invoiceQuery.isLoading && !invoiceQuery.error && (invoiceQuery.data ?? []).length > 0 && (
          <DataTable
            rows={invoiceQuery.data ?? []}
            getKey={(invoice) => invoice.number}
            columns={[
              {
                key: "number",
                header: "Fatura",
                render: (invoice) => invoice.number,
              },
              {
                key: "customer",
                header: "Cliente",
                render: (invoice) => invoice.customer,
              },
              {
                key: "products",
                header: "Produtos",
                render: (invoice) => invoice.products,
              },
              {
                key: "dueDate",
                header: "Vencimento",
                render: (invoice) => invoice.dueDate,
              },
              {
                key: "total",
                header: "Total",
                render: (invoice) => invoice.total,
              },
              {
                key: "method",
                header: "Meio",
                render: (invoice) => paymentMethodLabel(invoice.method).label,
              },
              {
                key: "status",
                header: "Status",
                render: (invoice) => (
                  <StatusBadge status={installmentStatusLabel(invoice.status)} />
                ),
              },
            ]}
          />
        )}
      </Card>
      {assetVertical && (
        <Card
          title="Recebíveis de ativos"
          description={
            hasVehicles
              ? "Parcelas de vendas e cobranças de imóveis ou veículos locados."
              : "Parcelas e cobranças dos imóveis locados."
          }
        >
          {receivableQuery.isLoading && (
            <div role="status" aria-label="Carregando recebíveis de ativos">
              <Skeleton className="table-skeleton" />
            </div>
          )}
          {receivableQuery.error && (
            <div role="alert" className="query-state query-error">
              <CircleAlert size={20} aria-hidden="true" />
              <div>
                <strong>Não foi possível carregar os recebíveis de ativos.</strong>
                <span>{receivableQuery.error.message}</span>
                <Button variant="secondary" onClick={() => void receivableQuery.refetch()}>
                  Tentar novamente
                </Button>
              </div>
            </div>
          )}
          {!receivableQuery.isLoading && !receivableQuery.error && receivables.length === 0 && (
            <EmptyState
              title="Nenhum recebível de ativo cadastrado"
              description="Os recebíveis de ativos aparecerão aqui quando existirem."
            />
          )}
          {!receivableQuery.isLoading && !receivableQuery.error && receivables.length > 0 && (
            <DataTable
              rows={receivables}
              getKey={(row) => row.id}
              columns={[
                { key: "agreement", header: "Contrato", render: (row) => row.agreement },
                { key: "customer", header: "Cliente", render: (row) => row.customer },
                { key: "asset", header: "Ativo", render: (row) => row.asset },
                { key: "sequence", header: "Parcela", render: (row) => row.sequence },
                { key: "due", header: "Vencimento", render: (row) => row.dueDate },
                { key: "original", header: "Original", render: (row) => row.original },
                { key: "updated", header: "Atualizado", render: (row) => row.updated },
                {
                  key: "status",
                  header: "Status",
                  render: (row) => <StatusBadge status={installmentStatusLabel(row.status)} />,
                },
              ]}
            />
          )}
        </Card>
      )}
    </div>
  );
}
