import { formatBRL } from "@yatta/domain";
import { CircleAlert, Search, UserPlus } from "lucide-react";
import { useMemo, useState } from "react";
import { Link } from "react-router-dom";
import { DataTable } from "../DataTable";
import { StatusBadge } from "../StatusBadge";
import { Button, Card, Skeleton } from "../ui";
import { usePortfolioCustomers, type PortfolioScope } from "../../data/portfolio-data";
import { installmentStatusLabel } from "../../lib/status-labels";
import { daysLateLabel, filterPortfolioCustomers } from "../../lib/portfolio-summary";

/** Lista de clientes PF/PJ (contrapartes) da carteira de veículos ou genérica. */
export function PortfolioCustomers({ scope }: { scope: PortfolioScope }) {
  const query = usePortfolioCustomers(scope);
  const [search, setSearch] = useState("");
  const [status, setStatus] = useState("TODOS");
  const [documentType, setDocumentType] = useState("TODOS");
  const all = useMemo(() => query.data ?? [], [query.data]);
  const rows = useMemo(
    () => filterPortfolioCustomers(all, search, status, documentType),
    [all, search, status, documentType],
  );
  const vehicles = scope.profile === "VEHICLES";
  const withAgreements = all.filter((customer) => customer.activeAgreements > 0).length;
  const overdue = all.filter((customer) => customer.daysLate > 0).length;
  const openBalance = all.reduce((sum, customer) => sum + customer.openBalanceCents, 0n);

  return (
    <Card
      title="Carteira de clientes"
      description={
        vehicles
          ? "Compradores, locatários e motoristas, pessoa física ou empresa, com contratos e situação financeira."
          : "Pessoas e empresas vinculadas a contratos e recebíveis."
      }
      action={
        <Link to="/clientes/novo">
          <Button>
            <UserPlus size={16} /> Novo cliente
          </Button>
        </Link>
      }
    >
      {!query.isLoading && !query.error && all.length > 0 && (
        <div className="funnel-strip" aria-label="Resumo dos clientes">
          <div>
            <strong>{all.length}</strong>
            <span>Clientes</span>
          </div>
          <div>
            <strong>{withAgreements}</strong>
            <span>Com contrato ativo</span>
          </div>
          <div>
            <strong>{overdue}</strong>
            <span>Em atraso</span>
          </div>
          <div>
            <strong>{formatBRL(openBalance)}</strong>
            <span>Saldo em aberto</span>
          </div>
        </div>
      )}
      <div className="toolbar">
        <div className="search-box">
          <Search size={17} aria-hidden="true" />
          <input
            aria-label="Buscar clientes"
            value={search}
            onChange={(event) => setSearch(event.target.value)}
            placeholder="Nome, CPF/CNPJ ou telefone"
          />
        </div>
        <select
          aria-label="Filtrar tipo de cliente"
          value={documentType}
          onChange={(event) => setDocumentType(event.target.value)}
        >
          <option value="TODOS">Pessoa física e jurídica</option>
          <option value="CPF">Pessoa física</option>
          <option value="CNPJ">Pessoa jurídica</option>
        </select>
        <select
          aria-label="Filtrar situação"
          value={status}
          onChange={(event) => setStatus(event.target.value)}
        >
          <option value="TODOS">Todas as situações</option>
          <option value="CURRENT">Em dia</option>
          <option value="OPEN">Em aberto</option>
          <option value="OVERDUE">Em atraso</option>
        </select>
      </div>

      {query.isLoading && (
        <div role="status" aria-label="Carregando clientes">
          <Skeleton className="table-skeleton" />
        </div>
      )}
      {query.error && (
        <div className="query-state query-error" role="alert">
          <CircleAlert size={20} aria-hidden="true" />
          <div>
            <strong>Não foi possível carregar os clientes.</strong>
            <span>{query.error.message}</span>
            <Button variant="secondary" onClick={() => void query.refetch()}>
              Tentar novamente
            </Button>
          </div>
        </div>
      )}
      {!query.isLoading && !query.error && rows.length === 0 && (
        <div className="empty-state">
          <strong>{all.length ? "Nenhum cliente encontrado" : "Nenhum cliente cadastrado"}</strong>
          <p>
            {all.length
              ? "Ajuste a busca ou os filtros."
              : "Cadastre o primeiro comprador ou motorista para registrar vendas e locações."}
          </p>
          {all.length ? (
            <Button
              variant="secondary"
              onClick={() => {
                setSearch("");
                setStatus("TODOS");
                setDocumentType("TODOS");
              }}
            >
              Limpar filtros
            </Button>
          ) : null}
        </div>
      )}
      {!query.isLoading && !query.error && rows.length > 0 && (
        <DataTable
          rows={rows}
          getKey={(customer) => customer.id}
          columns={[
            {
              key: "name",
              header: "Cliente",
              render: (customer) => (
                <span className="strong-link">
                  {customer.name}
                  <small>
                    {customer.documentType === "CNPJ" ? "Pessoa jurídica" : "Pessoa física"} ·{" "}
                    {customer.documentType} {customer.document}
                  </small>
                </span>
              ),
            },
            { key: "phone", header: "Telefone", render: (customer) => customer.phone },
            {
              key: "relationship",
              header: "Relação",
              render: (customer) => customer.relationship,
            },
            {
              key: "agreements",
              header: "Contratos ativos",
              render: (customer) => customer.activeAgreements,
            },
            {
              key: "balance",
              header: "Saldo em aberto",
              render: (customer) => formatBRL(customer.openBalanceCents),
            },
            {
              key: "daysLate",
              header: "Dias de atraso",
              render: (customer) => daysLateLabel(customer.daysLate),
            },
            {
              key: "status",
              header: "Situação",
              render: (customer) => (
                <StatusBadge status={installmentStatusLabel(customer.status)} />
              ),
            },
          ]}
        />
      )}
    </Card>
  );
}
