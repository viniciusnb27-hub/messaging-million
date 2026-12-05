import { formatBRL } from "@yatta/domain";
import { CarFront, CircleAlert, Home, Plus, Search } from "lucide-react";
import { useMemo, useState } from "react";
import { Link } from "react-router-dom";
import { GenerateContractButton } from "../contracts";
import { DataTable } from "../DataTable";
import { StatusBadge } from "../StatusBadge";
import { Button, Card, Skeleton } from "../ui";
import {
  portfolioKinds,
  usePortfolioAgreements,
  type PortfolioAgreement,
  type PortfolioScope,
} from "../../data/portfolio-data";
import {
  assetTypeLabel,
  contractStatusLabel,
  frequencyLabel,
  paymentMethodLabel,
} from "../../lib/status-labels";
import { filterPortfolioAgreements } from "../../lib/portfolio-summary";

const ACTIVE = new Set(["AWAITING_SIGNATURE", "ACTIVE", "OVERDUE", "SUSPENDED"]);

function billingLabel(agreement: PortfolioAgreement) {
  return agreement.kind === "VEHICLE_SALE"
    ? paymentMethodLabel(agreement.billing)
    : frequencyLabel(agreement.billing);
}

/** Vendas e locações (asset agreements) com geração da minuta do contrato. */
export function PortfolioContracts({ scope }: { scope: PortfolioScope }) {
  const query = usePortfolioAgreements(scope);
  const [search, setSearch] = useState("");
  const [kind, setKind] = useState("TODOS");
  const [status, setStatus] = useState("TODOS");
  const all = useMemo(() => query.data ?? [], [query.data]);
  const rows = useMemo(
    () => filterPortfolioAgreements(all, search, kind, status),
    [all, search, kind, status],
  );
  const kinds = portfolioKinds(scope);
  const vehiclesOnly = kinds.every((item) => item !== "PROPERTY_LEASE");
  const active = all.filter((agreement) => ACTIVE.has(agreement.status));
  const statuses = [...new Set(all.map((agreement) => agreement.status))];

  return (
    <Card
      title={vehiclesOnly ? "Vendas e locações" : "Contratos de vendas e locações"}
      description={
        vehiclesOnly
          ? "Vendas à vista e parceladas e locações de veículos. Gere a minuta do contrato para imprimir ou salvar em PDF."
          : "Vendas e locações com cronograma de recebíveis."
      }
      action={
        <div className="card-actions">
          {scope.vehicleSales && (
            <Link to="/operacoes/nova?tipo=vehicle-sale">
              <Button variant="secondary">
                <Plus size={16} /> Nova venda
              </Button>
            </Link>
          )}
          {scope.vehicleRentals && (
            <Link to="/operacoes/nova?tipo=vehicle-rental">
              <Button variant="secondary">
                <Plus size={16} /> Nova locação
              </Button>
            </Link>
          )}
        </div>
      }
    >
      {!query.isLoading && !query.error && all.length > 0 && (
        <div className="funnel-strip" aria-label="Resumo dos contratos">
          <div>
            <strong>{active.length}</strong>
            <span>Contratos em vigor</span>
          </div>
          {scope.vehicleSales && (
            <div>
              <strong>{active.filter((row) => row.kind === "VEHICLE_SALE").length}</strong>
              <span>Vendas em vigor</span>
            </div>
          )}
          {scope.vehicleRentals && (
            <div>
              <strong>{active.filter((row) => row.kind === "VEHICLE_RENTAL").length}</strong>
              <span>Locações em vigor</span>
            </div>
          )}
          <div>
            <strong>{all.filter((row) => row.status === "OVERDUE").length}</strong>
            <span>Em atraso</span>
          </div>
        </div>
      )}
      <div className="toolbar" aria-label="Filtros de contratos">
        <div className="search-box">
          <Search size={17} aria-hidden="true" />
          <input
            aria-label="Buscar contrato"
            value={search}
            onChange={(event) => setSearch(event.target.value)}
            placeholder="Número, cliente ou veículo"
          />
        </div>
        {kinds.length > 1 && (
          <select
            aria-label="Filtrar por tipo"
            value={kind}
            onChange={(event) => setKind(event.target.value)}
          >
            <option value="TODOS">Todos os tipos</option>
            {kinds.map((item) => (
              <option key={item} value={item}>
                {assetTypeLabel(item).label}
              </option>
            ))}
          </select>
        )}
        <select
          aria-label="Filtrar por status"
          value={status}
          onChange={(event) => setStatus(event.target.value)}
        >
          <option value="TODOS">Todos os status</option>
          {statuses.map((item) => (
            <option key={item} value={item}>
              {contractStatusLabel(item).label}
            </option>
          ))}
        </select>
      </div>

      {query.isLoading && (
        <div role="status" aria-label="Carregando contratos">
          <Skeleton className="table-skeleton" />
        </div>
      )}
      {query.error && (
        <div className="query-state query-error" role="alert">
          <CircleAlert size={20} aria-hidden="true" />
          <div>
            <strong>Não foi possível carregar os contratos.</strong>
            <span>{query.error.message}</span>
            <Button variant="secondary" onClick={() => void query.refetch()}>
              Tentar novamente
            </Button>
          </div>
        </div>
      )}
      {!query.isLoading && !query.error && rows.length === 0 && (
        <div className="empty-state">
          <strong>
            {all.length ? "Nenhum contrato encontrado" : "Nenhum contrato cadastrado"}
          </strong>
          <p>
            {all.length
              ? "Ajuste a busca ou os filtros."
              : "Registre uma venda ou locação para gerar o contrato e as cobranças."}
          </p>
        </div>
      )}
      {!query.isLoading && !query.error && rows.length > 0 && (
        <DataTable
          rows={rows}
          getKey={(agreement) => agreement.id}
          columns={[
            {
              key: "number",
              header: "Contrato",
              render: (agreement) => (
                <span className="strong-link">
                  {agreement.kind === "PROPERTY_LEASE" ? (
                    <Home size={15} aria-hidden="true" />
                  ) : (
                    <CarFront size={15} aria-hidden="true" />
                  )}{" "}
                  {agreement.number}
                </span>
              ),
            },
            { key: "customer", header: "Cliente", render: (agreement) => agreement.customer },
            {
              key: "asset",
              header: vehiclesOnly ? "Veículo" : "Bem",
              render: (agreement) => agreement.asset,
            },
            {
              key: "kind",
              header: "Tipo",
              render: (agreement) => assetTypeLabel(agreement.kind).label,
            },
            {
              key: "billing",
              header: "Pagamento",
              render: (agreement) => <StatusBadge status={billingLabel(agreement)} />,
            },
            {
              key: "amount",
              header: "Valor",
              render: (agreement) => (
                <span>
                  {formatBRL(agreement.amountCents)}
                  <small className="muted"> {agreement.detail}</small>
                </span>
              ),
            },
            {
              key: "status",
              header: "Status",
              render: (agreement) => <StatusBadge status={contractStatusLabel(agreement.status)} />,
            },
            {
              key: "document",
              header: "Documento",
              render: (agreement) =>
                agreement.kind === "PROPERTY_LEASE" ? (
                  <span className="muted">—</span>
                ) : (
                  <GenerateContractButton agreementId={agreement.id} kind={agreement.kind} />
                ),
            },
          ]}
        />
      )}
    </Card>
  );
}
