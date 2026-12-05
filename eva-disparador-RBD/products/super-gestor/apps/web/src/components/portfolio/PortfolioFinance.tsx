import { formatBRL } from "@yatta/domain";
import { ArrowRight, CircleAlert, CircleCheck, Landmark } from "lucide-react";
import { Link } from "react-router-dom";
import { DataTable } from "../DataTable";
import { StatusBadge } from "../StatusBadge";
import { Button, Card, EmptyState, Skeleton } from "../ui";
import { usePaymentSettings } from "../payments/use-payment-settings";
import {
  portfolioToday,
  usePortfolioReceivables,
  type PortfolioScope,
} from "../../data/portfolio-data";
import {
  asaasEnvironmentLabels,
  paymentGatewayLabels,
  type PaymentSettings,
} from "../../lib/payment-settings";
import { assetTypeLabel, installmentStatusLabel } from "../../lib/status-labels";
import {
  actionableReceivables,
  daysLateLabel,
  formatIsoDate,
  summarizeReceivables,
} from "../../lib/portfolio-summary";

/** Texto do aviso do gateway de recebimento escolhido pelo parceiro. */
export function gatewayNotice(settings: PaymentSettings): {
  title: string;
  description: string;
  ready: boolean;
} {
  const gateway = paymentGatewayLabels[settings.gateway];
  if (settings.gateway === "ASAAS") {
    const environment = asaasEnvironmentLabels[settings.asaasEnvironment];
    if (!settings.asaasKeyConfigured) {
      return {
        title: `Recebimentos pelo ${gateway} · ${environment}`,
        description:
          "A chave de API do Asaas ainda não foi cadastrada. Cadastre em Integrações para emitir Pix e boleto das parcelas pela conta do parceiro.",
        ready: false,
      };
    }
    return {
      title: `Recebimentos pelo ${gateway} · ${environment}`,
      description: settings.asaasWebhookConfigured
        ? "Pix e boleto das parcelas são emitidos pelo Asaas, com multa e mora informadas em cada cobrança. Os pagamentos baixam as parcelas automaticamente."
        : "Chave cadastrada. Falta confirmar o webhook do Asaas em Integrações para que os pagamentos baixem as parcelas automaticamente.",
      ready: settings.asaasWebhookConfigured,
    };
  }
  return {
    title: `Recebimentos: ${gateway}`,
    description:
      "As parcelas são registradas no sistema, sem gateway externo; a baixa é feita pela equipe. Para trocar o gateway, acesse Integrações.",
    ready: true,
  };
}

function GatewayNotice() {
  const query = usePaymentSettings();
  if (query.isLoading) {
    return (
      <div role="status" aria-label="Carregando gateway de recebimento">
        <Skeleton />
      </div>
    );
  }
  if (query.error || !query.data) {
    return (
      <aside className="notice" aria-label="Gateway de recebimento">
        <CircleAlert size={19} aria-hidden="true" />
        <div>
          <strong>Gateway de recebimento indisponível</strong>
          <p>{query.error?.message ?? "Não foi possível carregar os recebimentos."}</p>
        </div>
      </aside>
    );
  }
  const notice = gatewayNotice(query.data);
  const Icon = notice.ready ? CircleCheck : CircleAlert;
  return (
    <aside className="notice" aria-label="Gateway de recebimento">
      <Icon size={19} aria-hidden="true" />
      <div>
        <strong>{notice.title}</strong>
        <p>{notice.description}</p>
        <p>
          <Link to="/integracoes#recebimentos">
            Configurar recebimentos <ArrowRight size={13} aria-hidden="true" />
          </Link>
        </p>
      </div>
    </aside>
  );
}

/** Financeiro da carteira de veículos: gateway, resumo e parcelas que pedem ação. */
export function PortfolioFinance({ scope }: { scope: PortfolioScope }) {
  const query = usePortfolioReceivables(scope);
  const today = portfolioToday();
  const rows = query.data ?? [];
  const summary = summarizeReceivables(rows, today);
  const actionable = actionableReceivables(rows, today);
  const vehicles = scope.profile === "VEHICLES";

  return (
    <div className="page-stack">
      <GatewayNotice />
      {query.isLoading && (
        <div role="status" aria-label="Carregando recebíveis">
          <Skeleton className="table-skeleton" />
        </div>
      )}
      {query.error && (
        <div className="query-state query-error" role="alert">
          <CircleAlert size={20} aria-hidden="true" />
          <div>
            <strong>Não foi possível carregar os recebíveis.</strong>
            <span>{query.error.message}</span>
            <Button variant="secondary" onClick={() => void query.refetch()}>
              Tentar novamente
            </Button>
          </div>
        </div>
      )}
      {!query.isLoading && !query.error && (
        <>
          <section className="metric-grid metric-grid-four" aria-label="Resumo dos recebíveis">
            <article className="metric-card">
              <span>Em aberto</span>
              <strong>{formatBRL(summary.openCents)}</strong>
              <small>{summary.openCount} parcela(s), valores atualizados hoje</small>
            </article>
            <article className="metric-card">
              <span>Em atraso</span>
              <strong>{formatBRL(summary.overdueCents)}</strong>
              <small>
                {summary.overdueCount} parcela(s) · {summary.overdueCustomers} cliente(s)
              </small>
            </article>
            <article className="metric-card">
              <span>Vence em 7 dias</span>
              <strong>{formatBRL(summary.dueSoonCents)}</strong>
              <small>{summary.dueSoonCount} parcela(s)</small>
            </article>
            <article className="metric-card">
              <span>{vehicles ? "Vendas parceladas" : "Vendas"}</span>
              <strong>{formatBRL(summary.salesOpenCents)}</strong>
              <small>Locações em aberto: {formatBRL(summary.rentalsOpenCents)}</small>
            </article>
          </section>

          <Card
            title={vehicles ? "Recebíveis de veículos" : "Recebíveis"}
            description="Parcelas vencidas e as que vencem nos próximos 30 dias, com multa e mora calculadas na data de hoje."
            action={
              <Link
                className="yatta-button yatta-button-secondary yatta-button-sm"
                to="/recebiveis"
              >
                <Landmark size={14} aria-hidden="true" /> Ver todos os recebíveis
              </Link>
            }
          >
            {actionable.length === 0 ? (
              <EmptyState
                title={rows.length ? "Nada vencido nem a vencer em 30 dias" : "Nenhum recebível"}
                description={
                  rows.length
                    ? "As próximas parcelas aparecem aqui quando estiverem perto do vencimento."
                    : "As parcelas de vendas e locações aparecerão aqui quando existirem."
                }
              />
            ) : (
              <>
                <DataTable
                  rows={actionable}
                  getKey={(row) => row.id}
                  columns={[
                    { key: "customer", header: "Cliente", render: (row) => row.customer },
                    {
                      key: "agreement",
                      header: "Contrato",
                      render: (row) => (
                        <span>
                          {row.agreement}
                          <small className="muted">
                            {" "}
                            {assetTypeLabel(row.agreementType).label}
                          </small>
                        </span>
                      ),
                    },
                    {
                      key: "asset",
                      header: vehicles ? "Veículo" : "Bem",
                      render: (row) => row.asset,
                    },
                    { key: "sequence", header: "Parcela", render: (row) => row.sequence },
                    {
                      key: "due",
                      header: "Vencimento",
                      render: (row) => formatIsoDate(row.dueDate),
                    },
                    {
                      key: "original",
                      header: "Original",
                      render: (row) => formatBRL(row.originalCents),
                    },
                    {
                      key: "updated",
                      header: "Atualizado",
                      render: (row) => formatBRL(row.updatedCents),
                    },
                    {
                      key: "late",
                      header: "Atraso",
                      render: (row) => daysLateLabel(row.daysLate),
                    },
                    {
                      key: "status",
                      header: "Status",
                      render: (row) => <StatusBadge status={installmentStatusLabel(row.status)} />,
                    },
                  ]}
                />
                {actionable.length < rows.length && (
                  <p className="muted">
                    Mostrando {actionable.length} de {rows.length} parcelas em aberto.
                  </p>
                )}
              </>
            )}
          </Card>
        </>
      )}
    </div>
  );
}
