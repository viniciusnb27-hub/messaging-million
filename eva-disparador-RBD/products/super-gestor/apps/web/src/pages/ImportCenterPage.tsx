import { FileSpreadsheet, Play, Upload } from "lucide-react";
import { Badge, Button, Card } from "../components/ui";
import { DataTable } from "../components/DataTable";
import { useImportProfiles } from "../data/supergestor-data";
import { generalStatusLabel } from "../lib/status-labels";
import { StatusBadge } from "../components/StatusBadge";
import { CelomarImportPanel } from "../components/imports/celomar";
import { LutoImportBatches, LutoImportPanel, showLutoImport } from "../components/imports/luto";
import { useTenantRuntime } from "../config/TenantRuntime";
import { useAuth } from "../auth/AuthProvider";
import { env } from "../lib/env";
import { useCanManageStaffAccess } from "../lib/staff-access";

export function ImportCenterPage() {
  const query = useImportProfiles();
  const { tenant, hasModule } = useTenantRuntime();
  const { user } = useAuth();
  const vehicleContracts = hasModule("vehicle_sales") || hasModule("vehicle_rentals");
  const lutoImport = showLutoImport(hasModule, tenant.product.commercialProductCode);
  // Lotes gravados: só com o banco conectado (a demonstração continua igual).
  const { canManage } = useCanManageStaffAccess(tenant.slug, lutoImport ? user?.id : undefined);
  return (
    <div className="page-stack">
      <div className="page-actions">
        <p>
          Envio do arquivo → mapeamento → validação → duplicidades → simulação → aprovação →
          importação.
        </p>
        <Button>
          <Upload size={16} /> Nova importação
        </Button>
      </div>
      {vehicleContracts && <CelomarImportPanel tenantSlug={tenant.slug} />}
      {lutoImport && <LutoImportPanel tenantSlug={tenant.slug} />}
      {lutoImport && !env.useMocks && (
        <LutoImportBatches tenantSlug={tenant.slug} canManage={canManage} />
      )}
      <Card
        title="Perfis de importação"
        description="Mapeamentos reutilizáveis para planilhas e sistemas antigos."
      >
        <DataTable
          rows={query.data ?? []}
          getKey={(row) => row.id}
          columns={[
            { key: "name", header: "Perfil", render: (row) => row.name },
            {
              key: "entity",
              header: "Destino",
              render: (row) => generalStatusLabel(row.entityType).label,
            },
            {
              key: "format",
              header: "Formato",
              render: (row) => <Badge tone="info">{generalStatusLabel(row.format).label}</Badge>,
            },
            { key: "mappings", header: "Colunas", render: (row) => row.mappings },
            {
              key: "duplicates",
              header: "Duplicidade",
              render: (row) => generalStatusLabel(row.duplicatePolicy).label,
            },
            {
              key: "status",
              header: "Status",
              render: (row) => <StatusBadge status={generalStatusLabel(row.status)} />,
            },
            {
              key: "action",
              header: "",
              render: () => (
                <Button variant="ghost">
                  <Play size={15} /> Simular
                </Button>
              ),
            },
          ]}
        />
      </Card>
      <Card title="Migração rastreável">
        <div className="task-list">
          <div className="task-item">
            <FileSpreadsheet size={18} />
            <div>
              <strong>Rollback lógico</strong>
              <span>Cada entidade criada ou alterada possui snapshot de importação.</span>
            </div>
          </div>
        </div>
      </Card>
    </div>
  );
}
