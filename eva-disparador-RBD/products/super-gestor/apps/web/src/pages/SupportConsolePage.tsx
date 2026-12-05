import { Activity, Download, RefreshCcw, ShieldAlert } from "lucide-react";
import { Badge, Button, Card } from "../components/ui";
import { DataTable } from "../components/DataTable";
import { useTenantHealth } from "../data/supergestor-data";
import { generalStatusLabel } from "../lib/status-labels";
import { StatusBadge } from "../components/StatusBadge";

export function SupportConsolePage() {
  const query = useTenantHealth();
  return (
    <div className="page-stack">
      <div className="notice">
        <ShieldAlert size={20} />
        <div>
          <strong>Acesso de suporte auditado</strong>
          <p>Impersonação somente leitura, prazo, justificativa e limite de ações.</p>
        </div>
      </div>
      <Card
        title="Saúde dos parceiros"
        description="Integrações, filas, reconciliação e incidentes."
        action={
          <Button variant="secondary">
            <RefreshCcw size={16} /> Diagnosticar todos
          </Button>
        }
      >
        <DataTable
          rows={query.data ?? []}
          getKey={(row) => row.tenantId}
          columns={[
            { key: "tenant", header: "Parceiro", render: (row) => row.slug },
            {
              key: "status",
              header: "Ciclo de vida",
              render: (row) => <StatusBadge status={generalStatusLabel(row.status)} />,
            },
            {
              key: "integrations",
              header: "Integrações",
              render: (row) => (
                <Badge tone={row.failed ? "danger" : "success"}>
                  {row.healthy} saudáveis / {row.failed} falhas
                </Badge>
              ),
            },
            {
              key: "queues",
              header: "Filas",
              render: (row) =>
                `${row.inbox} entrada · ${row.outbox} saída · ${row.deadLetters} com falha`,
            },
            {
              key: "reconciliation",
              header: "Divergências",
              render: (row) => (
                <Badge tone={row.reconciliation ? "warning" : "success"}>
                  {row.reconciliation}
                </Badge>
              ),
            },
            {
              key: "incidents",
              header: "Críticos",
              render: (row) => (
                <Badge tone={row.criticalIncidents ? "danger" : "success"}>
                  {row.criticalIncidents}
                </Badge>
              ),
            },
            {
              key: "bundle",
              header: "",
              render: () => (
                <Button variant="ghost">
                  <Download size={15} /> Diagnóstico
                </Button>
              ),
            },
          ]}
        />
      </Card>
      <Card title="Roteiros de operação">
        <div className="task-list">
          <div className="task-item">
            <Activity size={18} />
            <div>
              <strong>Gateway de cobrança indisponível</strong>
              <span>Chave de bloqueio, preservação de comandos e reconciliação.</span>
            </div>
          </div>
          <div className="task-item">
            <Activity size={18} />
            <div>
              <strong>Pagamento sem baixa</strong>
              <span>Consulta externa, reprocessamento e auditoria.</span>
            </div>
          </div>
        </div>
      </Card>
    </div>
  );
}
