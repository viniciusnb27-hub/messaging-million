import { Building2, Car, Plus, Search } from "lucide-react";
import { Link } from "react-router-dom";
import { DataTable } from "../components/DataTable";
import { Button, Card, EmptyState, Skeleton } from "../components/ui";
import { StatusBadge } from "../components/StatusBadge";
import { assetStatusLabel, assetTypeLabel } from "../lib/status-labels";
import { useAssets } from "../data/assets-platform-data";
import { useTenantRuntime } from "../config/TenantRuntime";

export function AssetsPage() {
  const query = useAssets();
  const { hasModule } = useTenantRuntime();
  const propertyOnly =
    hasModule("property_leases") && !hasModule("vehicle_sales") && !hasModule("vehicle_rentals");
  if (query.isLoading) return <Skeleton className="dashboard-skeleton" />;
  if (query.error) {
    return (
      <EmptyState
        title="Não foi possível carregar o patrimônio"
        description={query.error.message}
      />
    );
  }

  const rows = (query.data ?? []).filter((row) => !propertyOnly || row.type === "PROPERTY");

  return (
    <Card
      title={propertyOnly ? "Imóveis cadastrados" : "Patrimônio"}
      description={
        propertyOnly
          ? "Imóveis disponíveis para os contratos de Gestão de Imóveis."
          : "Veículos e imóveis controlados em uma única base."
      }
      action={
        propertyOnly ? (
          <Link to="/operacoes/nova?tipo=property-lease">
            <Button>
              <Plus size={16} /> Nova locação
            </Button>
          </Link>
        ) : (
          <div className="inline-actions">
            <Link to="/operacoes/nova?tipo=vehicle">
              <Button variant="secondary">
                <Plus size={16} /> Veículo
              </Button>
            </Link>
            <Link to="/operacoes/nova?tipo=property">
              <Button>
                <Plus size={16} /> Imóvel
              </Button>
            </Link>
          </div>
        )
      }
    >
      <div className="toolbar">
        <div className="search-box">
          <Search size={17} />
          <input
            aria-label="Buscar ativos"
            placeholder={
              propertyOnly
                ? "Código, imóvel ou endereço"
                : "Código, modelo, placa, imóvel ou endereço"
            }
          />
        </div>
        {!propertyOnly && (
          <select aria-label="Filtrar tipo de ativo">
            <option>Todos os ativos</option>
            <option>Veículos</option>
            <option>Imóveis</option>
          </select>
        )}
      </div>

      <DataTable
        rows={rows}
        getKey={(row) => row.id}
        columns={[
          {
            key: "type",
            header: "Tipo",
            render: (row) =>
              propertyOnly ? (
                "Imóvel"
              ) : row.type === "VEHICLE" ? (
                <Car size={18} aria-label={assetTypeLabel(row.type).label} role="img" />
              ) : (
                <Building2 size={18} aria-label={assetTypeLabel(row.type).label} role="img" />
              ),
          },
          { key: "code", header: "Código", render: (row) => row.code },
          {
            key: "name",
            header: "Ativo",
            render: (row) => (
              <div className="strong-link">
                {row.name}
                <small>{row.description}</small>
              </div>
            ),
          },
          {
            key: "status",
            header: "Situação",
            render: (row) => <StatusBadge status={assetStatusLabel(row.status)} />,
          },
          { key: "value", header: "Valor", render: (row) => row.value },
        ]}
      />
    </Card>
  );
}
