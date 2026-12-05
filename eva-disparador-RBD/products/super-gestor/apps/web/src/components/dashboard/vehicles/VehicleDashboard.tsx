import {
  ArrowRight,
  CalendarClock,
  CarFront,
  CarTaxiFront,
  CircleAlert,
  FileClock,
  HandCoins,
  Percent,
  Wallet,
} from "lucide-react";
import { Link } from "react-router-dom";
import { Card, EmptyState, Skeleton } from "../../ui";
import { AgingBars } from "./AgingBars";
import { FleetStatus } from "./FleetStatus";
import { compactMoney, money, monthName, plural, shortDate } from "./format";
import { TopOverdueList } from "./TopOverdueList";
import { UpcomingDueList } from "./UpcomingDueList";
import { useVehicleDashboard } from "./use-vehicle-dashboard";
import { VehicleKpiCard } from "./VehicleKpiCard";
import {
  formatBasisPointsPercent,
  formatMonthlyRate,
  ratioBasisPoints,
  type VehicleDashboardData,
} from "./vehicle-dashboard-metrics";
import "./vehicles.css";

export interface VehicleDashboardProps {
  showSales: boolean;
  showRentals: boolean;
  demo?: boolean;
}

export function VehicleDashboard({ showSales, showRentals, demo = false }: VehicleDashboardProps) {
  const dashboard = useVehicleDashboard();
  if (dashboard.isLoading) return <Skeleton className="dashboard-skeleton" />;
  if (dashboard.error || !dashboard.data) {
    return (
      <EmptyState
        title="Não foi possível carregar o painel de veículos"
        description={dashboard.error?.message ?? "Tente novamente em instantes."}
      />
    );
  }
  return (
    <VehicleDashboardView
      data={dashboard.data}
      showSales={showSales}
      showRentals={showRentals}
      demo={demo}
    />
  );
}

export function VehicleDashboardView({
  data,
  showSales,
  showRentals,
  demo = false,
}: VehicleDashboardProps & { data: VehicleDashboardData }) {
  const { portfolio, sales, fleet, overdueRentals } = data;
  const delinquencyShare = ratioBasisPoints(
    portfolio.overdueBalanceCents,
    portfolio.openBalanceCents,
  );
  const month = monthName(data.referenceDate);

  return (
    <div className="page-stack vehicle-dashboard">
      <section className="vehicle-dashboard-hero">
        <div>
          <p className="eyebrow">OPERAÇÃO DE VEÍCULOS</p>
          <h2>Início</h2>
          <p>
            Carteira, inadimplência{showRentals ? ", frota" : ""} e vencimentos de{" "}
            {shortDate(data.referenceDate, true)}.
          </p>
        </div>
        <nav className="vehicle-dashboard-shortcuts" aria-label="Atalhos da operação">
          {showSales && (
            <Link className="button button-secondary" to="/vendas-veiculos">
              <CarFront size={17} /> Vendas
            </Link>
          )}
          {showRentals && (
            <Link className="button button-secondary" to="/locacoes-veiculos">
              <CarTaxiFront size={17} /> Locações
            </Link>
          )}
          <Link className="button button-primary" to="/recebiveis">
            <FileClock size={17} /> Recebíveis
          </Link>
        </nav>
      </section>

      {demo && (
        <div className="notice">
          <CircleAlert size={20} />
          <div>
            <strong>Dados de demonstração</strong>
            <p>Os números abaixo são fictícios, no porte da operação, até a conexão com o banco.</p>
          </div>
        </div>
      )}

      <section className="vehicle-kpi-grid" aria-label="Indicadores da operação de veículos">
        {showSales && (
          <VehicleKpiCard
            label="Carteira a vencer"
            value={compactMoney(portfolio.saleToMatureBalanceCents)}
            icon={<Wallet size={18} />}
            detail={
              <>
                Principal {money(portfolio.saleToMaturePrincipalCents)} · Juros{" "}
                {money(portfolio.saleToMatureInterestCents)}
              </>
            }
          >
            <small className="vehicle-kpi-foot">
              {plural(portfolio.saleToMatureInstallments, "parcela", "parcelas")} ·{" "}
              {plural(portfolio.saleOpenContracts, "contrato ativo", "contratos ativos")}
            </small>
          </VehicleKpiCard>
        )}
        <VehicleKpiCard
          label="Recebido no mês"
          value={compactMoney(portfolio.receivedMonthCents)}
          tone="positive"
          icon={<HandCoins size={18} />}
          detail={`${plural(portfolio.receivedMonthPayments, "pagamento", "pagamentos")} em ${month}`}
        />
        <VehicleKpiCard
          label="Inadimplência"
          value={compactMoney(portfolio.overdueBalanceCents)}
          tone={portfolio.overdueBalanceCents > 0n ? "danger" : "positive"}
          icon={<CircleAlert size={18} />}
          detail={`${plural(portfolio.overdueInstallments, "parcela vencida", "parcelas vencidas")} · ${formatBasisPointsPercent(delinquencyShare)} da carteira`}
        />
        {showSales && (
          <VehicleKpiCard
            label={`Vendas de ${month}`}
            value={String(sales.salesCount)}
            icon={<CarFront size={18} />}
            detail={`${sales.cashSalesCount} à vista · ${sales.installmentSalesCount} parceladas`}
          >
            <small className="vehicle-kpi-foot">Total {money(sales.salesTotalCents)}</small>
          </VehicleKpiCard>
        )}
        {showSales && (
          <VehicleKpiCard
            label="Ticket médio"
            value={compactMoney(sales.averageTicketCents)}
            icon={<Percent size={18} />}
            detail={`Taxa média ${formatMonthlyRate(sales.averageMonthlyRateBasisPoints)}`}
          >
            <small className="vehicle-kpi-foot">
              Financiado {money(sales.financedPrincipalCents)}
            </small>
          </VehicleKpiCard>
        )}
        {showRentals && (
          <VehicleKpiCard
            label="Ocupação da frota"
            value={formatBasisPointsPercent(fleet.occupancyBasisPoints)}
            tone={fleet.occupancyBasisPoints >= 8000 ? "positive" : "warning"}
            icon={<CarTaxiFront size={18} />}
            detail={`${fleet.rented} alugados de ${fleet.fleetTotal}`}
          >
            <small className="vehicle-kpi-foot">
              {fleet.available} disponíveis · {fleet.maintenance} em manutenção
            </small>
          </VehicleKpiCard>
        )}
      </section>

      <div className={showRentals ? "vehicle-dashboard-split" : undefined}>
        <Card
          title="Inadimplência por faixa"
          description="Saldo vencido por dias de atraso, vendas e locações"
          action={
            <Link className="text-link" to="/recebiveis">
              Ver recebíveis <ArrowRight size={15} />
            </Link>
          }
        >
          <AgingBars buckets={data.aging} />
        </Card>
        {showRentals && (
          <Card
            title="Frota de locação"
            description="Situação dos carros de aplicativo"
            action={
              <Link className="text-link" to="/locacoes-veiculos">
                Ver locações <ArrowRight size={15} />
              </Link>
            }
          >
            <FleetStatus fleet={fleet} overdueRentals={overdueRentals} />
          </Card>
        )}
      </div>

      <div className="vehicle-dashboard-split">
        <Card
          title="Próximos 7 dias"
          description="Vencimentos de hoje em diante"
          action={<CalendarClock size={18} aria-hidden="true" />}
        >
          <UpcomingDueList items={data.upcoming} />
        </Card>
        <Card
          title="Maiores atrasos"
          description="Clientes com parcela vencida há mais tempo"
          action={
            <Link className="text-link" to="/clientes">
              Ver clientes <ArrowRight size={15} />
            </Link>
          }
        >
          <TopOverdueList items={data.topOverdue} />
        </Card>
      </div>
    </div>
  );
}
