import { Building2, Plus } from "lucide-react";
import { Link } from "react-router-dom";
import { DataTable } from "../components/DataTable";
import { Button, Card, EmptyState, Skeleton } from "../components/ui";
import { usePropertyLeases } from "../data/assets-platform-data";
import { leaseStatusLabel } from "../lib/status-labels";
import { StatusBadge } from "../components/StatusBadge";

export function PropertyLeasesPage() {
  const query = usePropertyLeases();
  if (query.isLoading) return <Skeleton className="dashboard-skeleton" />;
  if (query.error) {
    return (
      <EmptyState title="Não foi possível carregar as locações" description={query.error.message} />
    );
  }

  return (
    <Card
      title="Gestão de Imóveis"
      description="Cadastre imóveis e acompanhe contratos, reajustes, garantias e cobranças mensais."
      action={
        <Link to="/operacoes/nova?tipo=property-lease">
          <Button>
            <Plus size={16} /> Nova locação
          </Button>
        </Link>
      }
    >
      <DataTable
        rows={query.data ?? []}
        getKey={(row) => row.id}
        columns={[
          {
            key: "number",
            header: "Contrato",
            render: (row) => (
              <span className="strong-link">
                <Building2 size={15} /> {row.number}
              </span>
            ),
          },
          { key: "tenant", header: "Devedor", render: (row) => row.tenant },
          { key: "type", header: "Pessoa", render: (row) => row.debtorType },
          { key: "phone", header: "Celular", render: (row) => row.debtorPhone },
          { key: "property", header: "Imóvel", render: (row) => row.property },
          { key: "rent", header: "Aluguel", render: (row) => row.monthlyRent },
          { key: "due", header: "Vencimento", render: (row) => `Dia ${row.dueDay}` },
          {
            key: "interest",
            header: "Juros ao dia",
            render: (row) =>
              `${(row.dailyInterestBasisPoints / 100).toFixed(2).replace(".", ",")}%`,
          },
          {
            key: "period",
            header: "Vigência",
            render: (row) => `${row.startsAt} a ${row.endsAt}`,
          },
          {
            key: "status",
            header: "Status",
            render: (row) => <StatusBadge status={leaseStatusLabel(row.status)} />,
          },
        ]}
      />
    </Card>
  );
}
