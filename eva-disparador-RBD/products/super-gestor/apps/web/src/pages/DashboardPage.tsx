import {
  ArrowRight,
  Building2,
  CarFront,
  CarTaxiFront,
  CircleAlert,
  Clock3,
  FileClock,
  FileSignature,
  HeartPulse,
  Plus,
  TrendingUp,
  Users,
} from "lucide-react";
import { Link } from "react-router-dom";
import { Badge, Card, EmptyState, Skeleton } from "../components/ui";
import { DataTable } from "../components/DataTable";
import { useCustomers, useDashboardData } from "../data/platform-data";
import { useAssetDashboard } from "../data/assets-platform-data";
import { useTenantRuntime } from "../config/TenantRuntime";
import { env } from "../lib/env";
import { resetDemoSession } from "../lib/demo-session";
import { useTeamData } from "../hooks/usePlatformData";
import { FlowOverviewPage } from "./FlowOverviewPage";
import type { TeamListRow } from "../repositories/platform";
import { useState } from "react";
import { saleStatusLabel } from "../lib/status-labels";
import { StatusBadge } from "../components/StatusBadge";
import { VehicleDashboard } from "../components/dashboard/vehicles";
import type { PlatformModule } from "@yatta/tenant-config";

export function countActiveSellers(rows: readonly TeamListRow[]) {
  return rows.filter(
    (member) =>
      member.status === "ATIVO" && member.role.toLocaleLowerCase("pt-BR").includes("vendedor"),
  ).length;
}

/** "1 parcela vencida", "2 parcelas vencidas". */
export function pluralize(count: number, singular: string, plural: string) {
  return `${count.toLocaleString("pt-BR")} ${count === 1 ? singular : plural}`;
}

/** Indicadores do painel de patrimônio que dependem de um módulo específico. */
const assetMetricModules: Record<string, PlatformModule> = {
  "Vendas parceladas": "vehicle_sales",
  "Veículos vendidos": "vehicle_sales",
  "Imóveis alugados": "property_leases",
  "Imóveis locados": "property_leases",
  "Veículos locados": "vehicle_rentals",
};

export function visibleAssetMetrics<T extends { label: string }>(
  metrics: readonly T[],
  hasModule: (module: PlatformModule) => boolean,
): T[] {
  return metrics.filter((metric) => {
    const module = assetMetricModules[metric.label];
    return !module || hasModule(module);
  });
}

function AssetDashboard() {
  const dashboard = useAssetDashboard();
  const { hasModule } = useTenantRuntime();
  const showVehicleSales = hasModule("vehicle_sales");
  const showPropertyLeases = hasModule("property_leases");
  const showVehicleRentals = hasModule("vehicle_rentals");
  if (dashboard.isLoading) return <Skeleton className="dashboard-skeleton" />;
  if (dashboard.error) {
    return (
      <EmptyState
        title="Não foi possível carregar o patrimônio"
        description={dashboard.error.message}
      />
    );
  }
  const data = dashboard.data ?? { metrics: [], sales: [], receivables: [] };
  const metrics = visibleAssetMetrics(data.metrics, hasModule);
  const overdueCount = data.receivables.filter((item) => item.status === "OVERDUE").length;
  const pendingTransfers = data.sales.filter(
    (sale) => sale.transfer && !["COMPLETED", "DONE", "CONCLUIDA"].includes(sale.transfer),
  ).length;
  const lines = [
    showVehicleSales ? "vendas parceladas de veículos" : undefined,
    showPropertyLeases ? "locações de imóveis" : undefined,
    showVehicleRentals ? "locações de veículos" : undefined,
  ].filter(Boolean);

  return (
    <div className="page-stack">
      <div className="notice">
        <CircleAlert size={20} />
        <div>
          <strong>Produto Patrimônio e Recebíveis</strong>
          <p>
            {lines.length > 0 ? `${lines.join(", ")} e ` : ""}segunda via usam o mesmo motor
            financeiro da Yatta.
          </p>
        </div>
      </div>

      <section className="metric-grid">
        {metrics.map((metric) => (
          <article className="metric-card" key={metric.label}>
            <span>{metric.label}</span>
            <strong>{metric.value}</strong>
            <small>{metric.delta}</small>
          </article>
        ))}
      </section>

      <div className="three-feature-grid">
        {showVehicleSales && (
          <Link className="feature-navigation-card" to="/vendas-veiculos">
            <CarFront size={23} />
            <div>
              <strong>Venda de veículos</strong>
              <span>À vista e parcelada</span>
            </div>
            <ArrowRight size={17} />
          </Link>
        )}
        {showPropertyLeases && (
          <Link className="feature-navigation-card" to="/locacoes-imoveis">
            <Building2 size={23} />
            <div>
              <strong>Gestão de Imóveis</strong>
              <span>Contratos de locação</span>
            </div>
            <ArrowRight size={17} />
          </Link>
        )}
        {showVehicleRentals && (
          <Link className="feature-navigation-card" to="/locacoes-veiculos">
            <CarTaxiFront size={23} />
            <div>
              <strong>Locação para motoristas</strong>
              <span>Aluguel semanal de veículos</span>
            </div>
            <ArrowRight size={17} />
          </Link>
        )}
      </div>

      <div className="two-column">
        {showVehicleSales && (
          <Card
            title="Vendas parceladas recentes"
            description="Contratos, saldos e situação da transferência"
            action={
              <Link className="text-link" to="/vendas-veiculos">
                Ver todas <ArrowRight size={15} />
              </Link>
            }
          >
            <DataTable
              rows={data.sales}
              getKey={(sale) => sale.id}
              columns={[
                { key: "customer", header: "Cliente", render: (sale) => sale.customer },
                { key: "vehicle", header: "Veículo", render: (sale) => sale.vehicle },
                {
                  key: "status",
                  header: "Status",
                  render: (sale) => <StatusBadge status={saleStatusLabel(sale.status)} />,
                },
                { key: "total", header: "Venda", render: (sale) => sale.total },
              ]}
            />
          </Card>
        )}

        <Card title="Atenções operacionais" description="Fila priorizada">
          <div className="task-list">
            <div className="task-item">
              <FileClock size={18} />
              <div>
                <strong>{pluralize(overdueCount, "parcela vencida", "parcelas vencidas")}</strong>
                <span>Valores atualizados para segunda via</span>
              </div>
            </div>
            {showVehicleSales && (
              <div className="task-item">
                <Clock3 size={18} />
                <div>
                  <strong>
                    {pluralize(
                      pendingTransfers,
                      "transferência pendente",
                      "transferências pendentes",
                    )}
                  </strong>
                  <span>Vendas de veículos ainda em processamento</span>
                </div>
              </div>
            )}
            <div className="task-item">
              <TrendingUp size={18} />
              <div>
                <strong>Portal de segunda via preparado</strong>
                <span>CPF/CNPJ + OTP + Pix ou boleto</span>
              </div>
            </div>
          </div>
        </Card>
      </div>
    </div>
  );
}

function PlansDashboard() {
  const data = useDashboardData();
  const customers = useCustomers();
  const team = useTeamData();
  const [resetRequested, setResetRequested] = useState(false);
  if (data.loading || customers.isLoading || team.isLoading)
    return <Skeleton className="dashboard-skeleton" />;
  if (data.error || customers.error || team.error) {
    return (
      <EmptyState
        title="Não foi possível carregar o painel"
        description={(data.error ?? customers.error ?? team.error)?.message ?? "Tente novamente."}
      />
    );
  }

  const customerRows = customers.data ?? [];
  const attentionRows = data.sales.slice(0, 4).map((sale, index) => ({
    id: sale.id,
    customer: sale.customer,
    issue:
      sale.status.includes("PAGAMENTO") || sale.status.includes("PAYMENT")
        ? "Pagamento pendente"
        : index % 2 === 0
          ? "Cadastro em revisão"
          : "Acesso pendente ao sistema",
    owner: sale.seller,
  }));
  const latestCustomers = customerRows.slice(0, 4);
  const pendingCount = attentionRows.length;
  const activeSellers = countActiveSellers(team.data ?? []);
  const metrics = [
    { label: "Clientes cadastrados", value: customerRows.length },
    { label: "Vendedores ativos", value: activeSellers },
    { label: "Pendências", value: pendingCount },
  ];
  const today = new Intl.DateTimeFormat("pt-BR", { dateStyle: "full" }).format(new Date());

  return (
    <div className="page-stack">
      <section className="dashboard-hero">
        <div>
          <p className="eyebrow">CRUZEIRO LIFE</p>
          <h2>Início</h2>
          <p>Organize os cadastros e acompanhe sua equipe.</p>
        </div>
        <Link className="button button-primary dashboard-primary-action" to="/clientes/novo">
          <Plus size={18} /> Cadastrar cliente
        </Link>
      </section>
      <div className="dashboard-date">{today}</div>
      <section className="dashboard-metrics" aria-label="Indicadores operacionais">
        {metrics.map((metric) => (
          <article className="dashboard-metric" key={metric.label}>
            <strong>{metric.value}</strong>
            <span>{metric.label}</span>
          </article>
        ))}
      </section>
      {env.useMocks && (
        <section className="dashboard-demo-guide" aria-label="Percurso da demonstração">
          <div>
            <strong>Quer explorar a demonstração?</strong>
            <span>Comece por um cadastro e acompanhe os fluxos da equipe.</span>
          </div>
          <nav aria-label="Atalhos da demonstração">
            <Link to="/clientes">
              <Users size={16} /> Abrir clientes
            </Link>
            <Link to="/equipe">
              <Users size={16} /> Abrir equipe
            </Link>
            <Link to="/contratos">
              <FileSignature size={16} /> Abrir contratos
            </Link>
            <Link to="/telemedicina">
              <HeartPulse size={16} /> Abrir telemedicina
            </Link>
          </nav>
        </section>
      )}
      <section className="dashboard-section">
        <div className="section-heading">
          <h2>Precisa de atenção</h2>
          <Link className="text-link" to="/clientes">
            Ver clientes <ArrowRight size={15} />
          </Link>
        </div>
        {attentionRows.length === 0 ? (
          <EmptyState
            title="Operação em dia"
            description="Não há pendências para a equipe neste momento."
          />
        ) : (
          <div className="dashboard-table-wrap">
            <table className="dashboard-table">
              <thead>
                <tr>
                  <th>Cliente</th>
                  <th>Pendência</th>
                  <th>Responsável</th>
                  <th>Ação</th>
                </tr>
              </thead>
              <tbody>
                {attentionRows.map((row) => (
                  <tr key={row.id}>
                    <td>
                      <strong>{row.customer}</strong>
                    </td>
                    <td>{row.issue}</td>
                    <td>{row.owner}</td>
                    <td>
                      <Link className="table-action" to="/clientes">
                        Abrir clientes
                      </Link>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>
      <section className="dashboard-section">
        <div className="section-heading">
          <h2>Últimos cadastros</h2>
          <Link className="text-link" to="/clientes">
            Ver todos <ArrowRight size={15} />
          </Link>
        </div>
        {latestCustomers.length === 0 ? (
          <EmptyState
            title="Nenhum cliente cadastrado"
            description="Comece cadastrando o primeiro cliente da equipe."
          />
        ) : (
          <div className="dashboard-table-wrap">
            <table className="dashboard-table">
              <thead>
                <tr>
                  <th>Nome</th>
                  <th>Origem</th>
                  <th>Vendedor responsável</th>
                  <th>Cadastro</th>
                  <th>Status</th>
                </tr>
              </thead>
              <tbody>
                {latestCustomers.map((customer) => (
                  <tr key={customer.id}>
                    <td>
                      <strong>{customer.holder || customer.name}</strong>
                    </td>
                    <td>
                      {env.useMocks ? "Demonstração · origem sintética" : "Informada no cadastro"}
                    </td>
                    <td>{customer.seller}</td>
                    <td>{env.useMocks ? "22/09/2026" : "—"}</td>
                    <td>
                      <Badge tone={customer.balance === "Vencido" ? "warning" : "success"}>
                        {customer.balance === "Vencido" ? "Dados pendentes" : "Completo"}
                      </Badge>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>
      {env.useMocks && (
        <section className="demo-reset-panel" aria-label="Controle da demonstração">
          <div>
            <p className="eyebrow">AMBIENTE DE HOMOLOGAÇÃO</p>
            <h2>Dados fictícios para apresentação</h2>
            <p>
              Reinicie a sessão para remover cadastros, vendedores e contratos criados durante o
              teste.
            </p>
          </div>
          {!resetRequested ? (
            <button
              className="button button-secondary"
              type="button"
              onClick={() => setResetRequested(true)}
            >
              Reiniciar demonstração
            </button>
          ) : (
            <div
              className="demo-reset-confirm"
              role="dialog"
              aria-label="Confirmar reinício da demonstração"
            >
              <strong>Remover dados criados nesta sessão?</strong>
              <span>A ação limpa somente dados fake locais e não altera dados externos.</span>
              <div className="card-actions">
                <button
                  className="button button-secondary"
                  type="button"
                  onClick={() => setResetRequested(false)}
                >
                  Cancelar
                </button>
                <button
                  className="button button-danger"
                  type="button"
                  onClick={() => {
                    resetDemoSession();
                    setResetRequested(false);
                  }}
                >
                  Confirmar reinício
                </button>
              </div>
            </div>
          )}
        </section>
      )}
    </div>
  );
}

export type DashboardKind = "vehicles" | "flow" | "assets" | "plans";

/**
 * Escolhe o painel inicial. Tenants com venda ou locação de veículos (Celomar)
 * veem o painel da operação de veículos; planos e benefícios só aparecem para
 * quem tem esses módulos; o restante vê o painel genérico de contratos.
 */
export function resolveDashboardKind(
  commercialProductCode: string | undefined,
  hasModule: (module: PlatformModule) => boolean,
): DashboardKind {
  if (hasModule("vehicle_sales") || hasModule("vehicle_rentals")) return "vehicles";
  if (commercialProductCode === "EVA_FLOW") return "flow";
  if (
    commercialProductCode === "YATTA_PATRIMONIO_RECEBIVEIS" ||
    (commercialProductCode !== "CRUZEIRO_LIFE" && hasModule("assets"))
  ) {
    return "assets";
  }
  // Painel de planos e benefícios só para quem tem esses módulos (ex.: Luto);
  // o padrão dos demais parceiros é o de contratos e recebíveis.
  if (
    commercialProductCode === "CRUZEIRO_LIFE" ||
    hasModule("funeral_assistance") ||
    hasModule("telemedicine")
  ) {
    return "plans";
  }
  return "flow";
}

export function DashboardPage() {
  const { hasModule, tenant } = useTenantRuntime();
  switch (resolveDashboardKind(tenant.product.commercialProductCode, hasModule)) {
    case "vehicles":
      return (
        <VehicleDashboard
          showSales={hasModule("vehicle_sales")}
          showRentals={hasModule("vehicle_rentals")}
          demo={env.useMocks}
        />
      );
    case "flow":
      return <FlowOverviewPage />;
    case "assets":
      return <AssetDashboard />;
    default:
      return <PlansDashboard />;
  }
}
