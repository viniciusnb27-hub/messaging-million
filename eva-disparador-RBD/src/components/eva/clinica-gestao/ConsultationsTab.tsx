import { useState } from "react";
import { Link } from "react-router-dom";
import { CalendarCheck, CalendarX, CircleHelp, ClipboardList, TriangleAlert } from "lucide-react";
import {
  ErrorDataState,
  KpiCard,
  KpiGrid,
  LoadingState,
  Pagination,
  ResponsiveTable,
  type ResponsiveColumn,
} from "@/components/eva/ds";
import { EmptyState, GlassCard, PageHeader, StatusBadge } from "@/components/eva/primitives";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import {
  isClinicBackofficeForbidden,
  useClinicConsultations,
  type ClinicConsultation,
  type ClinicConsultationKind,
  type ClinicConsultationStatus,
} from "@/lib/eva/clinic-backoffice";

const PAGE_SIZE = 50;
const NO_DATA = "sem dado";

const KIND_LABEL: Record<ClinicConsultationKind, string> = {
  PA: "Pronto atendimento",
  AGENDADA: "Agendada",
  SESSAO: "Sessão",
  PAGA: "Paga",
};

const PERIODS = [
  { value: 7, label: "Últimos 7 dias" },
  { value: 30, label: "Últimos 30 dias" },
  { value: 90, label: "Últimos 90 dias" },
];

const STATUS_LABEL: Record<ClinicConsultationStatus, string> = {
  requested: "Pedida",
  confirmed: "Confirmada",
  cancelled: "Cancelada",
  unknown: "Sem resposta da clínica",
  failed: "Com falha",
};

const STATUS_FILTERS = [
  { value: "", label: "Todos" },
  ...Object.entries(STATUS_LABEL).map(([value, label]) => ({ value, label })),
];

function statusTone(status: ClinicConsultationStatus) {
  if (status === "confirmed") return "success" as const;
  if (status === "failed" || status === "cancelled") return "danger" as const;
  if (status === "unknown") return "warning" as const;
  return "neutral" as const;
}

function formatDate(value: string | null) {
  if (!value) return NO_DATA;
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return NO_DATA;
  return date.toLocaleString("pt-BR", {
    timeZone: "America/Sao_Paulo",
    day: "2-digit",
    month: "2-digit",
    year: "numeric",
    hour: "2-digit",
    minute: "2-digit",
  });
}

const columns: ResponsiveColumn<ClinicConsultation>[] = [
  {
    key: "patient",
    header: "Paciente",
    primary: true,
    cell: (row) =>
      row.client_id ? (
        <Link
          to={`/crm/clientes/${row.client_id}`}
          className="break-words font-medium underline-offset-4 hover:underline"
        >
          {row.client_label ?? "Abrir ficha"}
        </Link>
      ) : (
        <span className="break-words">{row.client_label ?? NO_DATA}</span>
      ),
  },
  { key: "kind", header: "Tipo", cell: (row) => KIND_LABEL[row.kind] ?? NO_DATA },
  { key: "specialty", header: "Especialidade", cell: (row) => row.specialty ?? NO_DATA },
  {
    key: "date",
    header: "Data",
    cell: (row) => formatDate(row.scheduled_for ?? row.created_at),
  },
  {
    key: "status",
    header: "Situação",
    cell: (row) => (
      <StatusBadge tone={statusTone(row.status)}>{STATUS_LABEL[row.status]}</StatusBadge>
    ),
  },
];

export default function ConsultationsTab() {
  const runtime = useEvaV11Runtime();
  const [status, setStatus] = useState("");
  const [days, setDays] = useState(30);
  const [page, setPage] = useState(1);

  const query = useClinicConsultations(runtime.data?.empresaId, {
    status: status || undefined,
    days,
    limit: PAGE_SIZE,
    offset: (page - 1) * PAGE_SIZE,
  });

  const forbidden = query.isError && isClinicBackofficeForbidden(query.error);
  const data = query.data;
  const summary = data?.summary;

  return (
    <div className="space-y-6">
      <PageHeader
        eyebrow="Gestão da Clínica"
        title="Consultas"
        description="Pedidos de consulta e atendimentos, só com a situação de cada um. Não mostra conteúdo clínico. Só leitura."
      />
      <GlassCard className="p-4">
        <div className="grid gap-3 sm:grid-cols-2">
          <label className="grid gap-1.5 text-xs font-medium text-muted-foreground">
            Situação
            <select
              value={status}
              onChange={(event) => {
                setStatus(event.target.value);
                setPage(1);
              }}
              className="h-11 w-full rounded-md border border-input bg-background px-3 text-sm text-foreground"
            >
              {STATUS_FILTERS.map((item) => (
                <option key={item.value} value={item.value}>
                  {item.label}
                </option>
              ))}
            </select>
          </label>
          <label className="grid gap-1.5 text-xs font-medium text-muted-foreground">
            Período
            <select
              value={days}
              onChange={(event) => {
                setDays(Number(event.target.value));
                setPage(1);
              }}
              className="h-11 w-full rounded-md border border-input bg-background px-3 text-sm text-foreground"
            >
              {PERIODS.map((item) => (
                <option key={item.value} value={item.value}>
                  {item.label}
                </option>
              ))}
            </select>
          </label>
        </div>
      </GlassCard>

      {runtime.isLoading || query.isLoading ? (
        <LoadingState rows={3} label="Carregando consultas" />
      ) : forbidden ? (
        <EmptyState title="Sem acesso" description="Você não tem acesso à gestão da Clínica." />
      ) : query.isError ? (
        <ErrorDataState onRetry={() => void query.refetch()} />
      ) : (
        <>
          <KpiGrid>
            <KpiCard
              label="Pedidas"
              value={summary?.requested ?? 0}
              icon={ClipboardList}
              helper="No período"
            />
            <KpiCard
              label="Confirmadas"
              value={summary?.confirmed ?? 0}
              icon={CalendarCheck}
              tone="success"
            />
            <KpiCard
              label="Canceladas"
              value={summary?.cancelled ?? 0}
              icon={CalendarX}
              tone="danger"
            />
            <KpiCard
              label="Sem resposta"
              value={summary?.unknown ?? 0}
              icon={CircleHelp}
              tone="warning"
            />
            <KpiCard
              label="Com falha"
              value={summary?.failed ?? 0}
              icon={TriangleAlert}
              tone="danger"
            />
          </KpiGrid>
          <ResponsiveTable
            caption="Consultas da Clínica"
            columns={columns}
            rows={data?.items ?? []}
            getRowKey={(row) => row.id}
            empty={
              <EmptyState
                title="Nenhuma consulta no período"
                description="Mude a situação ou aumente o período para ver outras consultas."
              />
            }
          />
          <Pagination
            page={page}
            pageSize={PAGE_SIZE}
            total={data?.total ?? 0}
            onPageChange={setPage}
          />
        </>
      )}
    </div>
  );
}
