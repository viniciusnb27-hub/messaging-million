import { CarTaxiFront, Plus } from "lucide-react";
import { Link } from "react-router-dom";
import { DataTable } from "../components/DataTable";
import { Button, Card, EmptyState, Skeleton } from "../components/ui";
import { useVehicleRentals } from "../data/assets-platform-data";
import { frequencyLabel, leaseStatusLabel } from "../lib/status-labels";
import { StatusBadge } from "../components/StatusBadge";
import { GenerateContractButton } from "../components/contracts";

export function VehicleRentalsPage() {
  const query = useVehicleRentals();
  if (query.isLoading) return <Skeleton className="dashboard-skeleton" />;
  if (query.error) {
    return (
      <EmptyState title="Não foi possível carregar as locações" description={query.error.message} />
    );
  }

  return (
    <Card
      title="Locação de veículos"
      description="Operação para motoristas de aplicativo, quilometragem, multas e manutenção."
      action={
        <Link to="/operacoes/nova?tipo=vehicle-rental">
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
              <Link
                className="strong-link"
                to={`/locacoes-veiculos/${encodeURIComponent(row.id)}`}
                aria-label={`Abrir locação ${row.number}`}
              >
                <CarTaxiFront size={15} /> {row.number}
              </Link>
            ),
          },
          {
            key: "driver",
            header: "Motorista",
            render: (row) => (
              <Link className="table-link" to={`/locacoes-veiculos/${encodeURIComponent(row.id)}`}>
                {row.driver}
              </Link>
            ),
          },
          { key: "vehicle", header: "Veículo", render: (row) => row.vehicle },
          {
            key: "frequency",
            header: "Cobrança",
            render: (row) => <StatusBadge status={frequencyLabel(row.frequency)} />,
          },
          { key: "rent", header: "Valor", render: (row) => row.rent },
          { key: "due", header: "Vencimento", render: (row) => row.dueDay },
          { key: "mileage", header: "Quilometragem", render: (row) => row.mileage },
          {
            key: "status",
            header: "Status",
            render: (row) => <StatusBadge status={leaseStatusLabel(row.status)} />,
          },
          {
            key: "document",
            header: "Documento",
            render: (row) => <GenerateContractButton agreementId={row.id} kind="VEHICLE_RENTAL" />,
          },
        ]}
      />
    </Card>
  );
}
