import { CircleAlert, Search, UserPlus } from "lucide-react";
import { Link } from "react-router-dom";
import { useMemo, useState } from "react";
import { DataTable } from "../components/DataTable";
import { Badge, Button, Card, Skeleton } from "../components/ui";
import { useAssetCustomers } from "../data/assets-platform-data";
import { type CustomerRow, useCustomers } from "../data/platform-data";
import { useTenantRuntime } from "../config/TenantRuntime";
import { generalStatusLabel } from "../lib/status-labels";
import { StatusBadge } from "../components/StatusBadge";
import { PortfolioCustomers } from "../components/portfolio/PortfolioCustomers";
import { usePortfolioScope } from "../data/portfolio-data";
import { tenantHasVehicles, withoutVehicleCounterparties } from "../lib/vehicle-content-guard";

export function filterFamilyCustomers(
  rows: readonly CustomerRow[],
  search: string,
  seller: string,
  status: string,
) {
  const term = search.trim().toLocaleLowerCase("pt-BR");
  return rows.filter((customer) => {
    const normalizedStatus =
      customer.balance === "Vencido"
        ? "OVERDUE"
        : customer.funeral === "SUSPENSO"
          ? "SUSPENDED"
          : "ACTIVE";
    return (
      (!term ||
        [customer.name, customer.holder, customer.phone]
          .join(" ")
          .toLocaleLowerCase("pt-BR")
          .includes(term)) &&
      (seller === "TODOS" || customer.seller === seller) &&
      (status === "TODOS" || normalizedStatus === status)
    );
  });
}

export function filterAssetCustomers<
  T extends {
    name: string;
    document: string;
    contact: string;
    relationship: string;
    status: string;
  },
>(rows: readonly T[], search: string, status: string) {
  const term = search.trim().toLocaleLowerCase("pt-BR");
  return rows.filter(
    (customer) =>
      (!term ||
        [customer.name, customer.document, customer.contact, customer.relationship]
          .join(" ")
          .toLocaleLowerCase("pt-BR")
          .includes(term)) &&
      (status === "TODOS" || customer.status === status),
  );
}

/**
 * Clientes: carteira de contrapartes PF/PJ (veículos, imóveis e cobranças) por
 * padrão; base de famílias só na Cruzeiro do Sul (CRUZEIRO_LIFE) ou com planos funerários ou
 * telemedicina.
 */
export function CustomersPage() {
  const scope = usePortfolioScope();
  if (scope.profile === "FUNERAL") return <FamilyCustomersPage />;
  return <PortfolioCustomers scope={scope} />;
}

function FamilyCustomersPage() {
  const { hasModule, tenant } = useTenantRuntime();
  const isFlow = tenant.product.commercialProductCode === "EVA_FLOW";
  const assetVertical = hasModule("assets");
  const familyQuery = useCustomers();
  const assetQuery = useAssetCustomers();
  const [search, setSearch] = useState("");
  const [seller, setSeller] = useState("TODOS");
  const [status, setStatus] = useState("TODOS");
  const familyRows = useMemo(
    () => filterFamilyCustomers(familyQuery.data ?? [], search, seller, status),
    [familyQuery.data, seller, status, search],
  );
  const hasVehicles = tenantHasVehicles(hasModule);
  const assetRows = useMemo(() => {
    const rows = filterAssetCustomers(assetQuery.data ?? [], search, status);
    return hasVehicles ? rows : withoutVehicleCounterparties(rows);
  }, [assetQuery.data, status, search, hasVehicles]);
  const sellers = [
    ...new Set((familyQuery.data ?? []).map((customer) => customer.seller).filter(Boolean)),
  ];
  const query = familyQuery;

  return (
    <Card
      title={assetVertical ? "Base de famílias e clientes" : "Base de famílias"}
      description={
        isFlow
          ? "Pessoas e empresas vinculadas a contratos de qualquer produto ou serviço."
          : assetVertical
            ? hasVehicles
              ? "Famílias e seus produtos, além de compradores, locatários e motoristas vinculados aos ativos."
              : "Famílias e seus produtos, além de locatários vinculados aos imóveis."
            : "Uma pessoa existe uma única vez e participa dos produtos por função."
      }
      action={
        <Link to="/clientes/novo">
          <Button>
            <UserPlus size={16} /> Novo cliente
          </Button>
        </Link>
      }
    >
      <div className="toolbar">
        <div className="search-box">
          <Search size={17} aria-hidden="true" />
          <input
            aria-label="Buscar clientes"
            value={search}
            onChange={(event) => setSearch(event.target.value)}
            placeholder={
              assetVertical
                ? "Nome, CPF/CNPJ, contrato ou ativo"
                : "Nome, CPF, telefone ou contrato"
            }
          />
        </div>
        <select
          aria-label="Filtrar responsável"
          value={seller}
          onChange={(event) => setSeller(event.target.value)}
        >
          <option value="TODOS">Todos os responsáveis</option>
          {sellers.map((name) => (
            <option key={name} value={name}>
              {name}
            </option>
          ))}
        </select>
        <select
          aria-label="Filtrar situação"
          value={status}
          onChange={(event) => setStatus(event.target.value)}
        >
          <option value="TODOS">Todos os status</option>
          <option value="ACTIVE">Ativo</option>
          <option value="OVERDUE">Vencido</option>
          <option value="SUSPENDED">Suspenso</option>
        </select>
        <select
          aria-label="Filtrar origem (indisponível na demonstração)"
          title="O filtro de origem será habilitado quando a origem estiver disponível na base."
          disabled
        >
          <option>Origem · em breve</option>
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

      {!query.isLoading && !query.error && familyRows.length === 0 && (
        <div className="empty-state">
          <strong>
            {query.data?.length ? "Nenhuma família encontrada" : "Nenhuma família cadastrada"}
          </strong>
          <p>
            {query.data?.length
              ? "Ajuste a busca ou os filtros."
              : "Cadastre a primeira família para começar a operação."}
          </p>
          {query.data?.length ? (
            <Button
              variant="secondary"
              onClick={() => {
                setSearch("");
                setSeller("TODOS");
                setStatus("TODOS");
              }}
            >
              Limpar filtros
            </Button>
          ) : null}
        </div>
      )}

      {!query.isLoading && !query.error && familyRows.length > 0 && (
        <DataTable
          rows={familyRows}
          getKey={(customer) => customer.id}
          columns={[
            {
              key: "name",
              header: "Família",
              render: (customer) => (
                <Link className="strong-link" to={`/clientes/${customer.id}`}>
                  {customer.name}
                  <small>{customer.holder}</small>
                </Link>
              ),
            },
            {
              key: "phone",
              header: "Contato",
              render: (customer) => customer.phone,
            },
            {
              key: "funeral",
              header: "Funeral",
              render: (customer) => <StatusBadge status={generalStatusLabel(customer.funeral)} />,
            },
            {
              key: "telemedicine",
              header: "Telemedicina",
              render: (customer) => (
                <StatusBadge status={generalStatusLabel(customer.telemedicine)} />
              ),
            },
            {
              key: "seller",
              header: "Vendedor",
              render: (customer) => customer.seller,
            },
            {
              key: "origin",
              header: "Origem",
              render: () => <span className="muted">Origem não informada</span>,
            },
            {
              key: "balance",
              header: "Financeiro",
              render: (customer) => (
                <Badge tone={customer.balance === "Em dia" ? "success" : "danger"}>
                  {customer.balance}
                </Badge>
              ),
            },
          ]}
        />
      )}
      {assetVertical && (
        <section className="customers-subsection" aria-labelledby="asset-counterparties-heading">
          <div className="section-heading">
            <h2 id="asset-counterparties-heading">Clientes e empresas de ativos</h2>
            <Link to="/operacoes/nova?tipo=counterparty">
              <Button variant="secondary">Nova contraparte</Button>
            </Link>
          </div>
          <p className="muted-copy">Contrapartes de vendas, locações e outros ativos.</p>
          {assetQuery.isLoading && (
            <div role="status" aria-label="Carregando clientes de ativos">
              <Skeleton className="table-skeleton" />
            </div>
          )}
          {assetQuery.error && (
            <div className="query-state query-error" role="alert">
              <CircleAlert size={20} aria-hidden="true" />
              <div>
                <strong>Não foi possível carregar os clientes de ativos.</strong>
                <span>{assetQuery.error.message}</span>
                <Button variant="secondary" onClick={() => void assetQuery.refetch()}>
                  Tentar novamente
                </Button>
              </div>
            </div>
          )}
          {!assetQuery.isLoading && !assetQuery.error && assetRows.length === 0 && (
            <div className="empty-state">
              <strong>
                {assetQuery.data?.length
                  ? "Nenhum cliente de ativo encontrado"
                  : "Nenhum cliente de ativo cadastrado"}
              </strong>
              <p>
                {assetQuery.data?.length
                  ? "Ajuste a busca ou os filtros."
                  : "As contrapartes dos ativos aparecerão aqui."}
              </p>
            </div>
          )}
          {!assetQuery.isLoading && !assetQuery.error && assetRows.length > 0 && (
            <DataTable
              rows={assetRows}
              getKey={(customer) => customer.id}
              columns={[
                {
                  key: "name",
                  header: "Cliente",
                  render: (customer) => (
                    <Link className="strong-link" to={`/clientes/${customer.id}`}>
                      {customer.name}
                      <small>
                        {customer.documentType} · {customer.document}
                      </small>
                    </Link>
                  ),
                },
                { key: "contact", header: "Contato", render: (customer) => customer.contact },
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
                  header: "Saldo aberto",
                  render: (customer) => customer.openBalance,
                },
                {
                  key: "status",
                  header: "Situação",
                  render: (customer) => (
                    <StatusBadge status={generalStatusLabel(customer.status)} />
                  ),
                },
              ]}
            />
          )}
        </section>
      )}
    </Card>
  );
}
