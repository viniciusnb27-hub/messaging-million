import { useEffect, useState } from "react";
import { Link } from "react-router-dom";
import { Search } from "lucide-react";
import {
  CLIENT_STATUSES,
  CLIENT_STATUS_LABEL,
  ClientStatusBadge,
  ErrorDataState,
  FILTER_ALL,
  FILTER_BAR_DEFAULT,
  FilterBar,
  LoadingState,
  Pagination,
  ResponsiveTable,
  isClientStatus,
  type FilterBarValue,
  type ResponsiveColumn,
} from "@/components/eva/ds";
import { EmptyState, GlassCard, PageHeader } from "@/components/eva/primitives";
import { Input } from "@/components/ui/input";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import {
  isClinicBackofficeForbidden,
  useClinicPatients,
  type ClinicPatient,
} from "@/lib/eva/clinic-backoffice";

const PAGE_SIZE = 50;
const DEBOUNCE_MS = 300;
const NO_DATA = "sem dado";

function formatDay(value: string | null) {
  if (!value) return NO_DATA;
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return NO_DATA;
  return new Intl.DateTimeFormat("pt-BR", {
    dateStyle: "short",
    timeZone: "America/Sao_Paulo",
  }).format(date);
}

const ROLE_LABEL = { TITULAR: "Titular", DEPENDENTE: "Dependente" } as const;

const columns: ResponsiveColumn<ClinicPatient>[] = [
  {
    key: "name",
    header: "Paciente",
    primary: true,
    cell: (row) => (
      <Link
        to={`/crm/clientes/${row.client_id}`}
        className="inline-flex min-h-11 items-center break-words font-medium text-primary underline-offset-4 hover:underline"
      >
        {row.name}
      </Link>
    ),
  },
  { key: "cpf", header: "CPF", cell: (row) => row.cpf_masked ?? NO_DATA },
  { key: "status", header: "Status", cell: (row) => <ClientStatusBadge status={row.status} /> },
  { key: "plan", header: "Plano", cell: (row) => row.plan_label ?? NO_DATA },
  {
    key: "role",
    header: "Titular ou dependente",
    cell: (row) => (row.role ? ROLE_LABEL[row.role] : NO_DATA),
  },
  { key: "deps", header: "Dependentes", cell: (row) => String(row.dependents_count ?? 0) },
  {
    key: "lsx",
    header: "Vínculo LSX",
    cell: (row) => (row.lsx_linked ? "Vinculado" : "Sem vínculo"),
  },
  { key: "last", header: "Última consulta", cell: (row) => formatDay(row.last_consultation_at) },
  { key: "valid", header: "Validade", cell: (row) => formatDay(row.paid_until) },
];

export default function PatientsTab() {
  const runtime = useEvaV11Runtime();
  const empresaId = runtime.data?.empresaId ?? null;
  const [text, setText] = useState("");
  const [search, setSearch] = useState("");
  const [filters, setFilters] = useState<FilterBarValue>(FILTER_BAR_DEFAULT);
  const [page, setPage] = useState(1);

  useEffect(() => {
    const timer = setTimeout(() => {
      setSearch(text.trim());
      setPage(1);
    }, DEBOUNCE_MS);
    return () => clearTimeout(timer);
  }, [text]);

  const status = filters.status === FILTER_ALL ? undefined : filters.status;
  const query = useClinicPatients(empresaId, {
    search,
    status,
    limit: PAGE_SIZE,
    offset: (page - 1) * PAGE_SIZE,
  });

  const forbidden = query.isError && isClinicBackofficeForbidden(query.error);
  const counts = query.data?.counts ?? {};
  const total = query.data?.total ?? 0;
  const rows = query.data?.items ?? [];

  return (
    <div className="space-y-6">
      <PageHeader
        eyebrow="Gestão da Clínica"
        title="Pacientes"
        description="Clientes com serviço de saúde, plano, vínculo com a LSX e última consulta. Só leitura; a ficha completa fica em Clientes."
      />
      <GlassCard className="p-4">
        <label className="grid gap-1.5 text-xs font-medium text-muted-foreground">
          Buscar paciente
          <span className="relative block">
            <Search
              className="pointer-events-none absolute left-3 top-1/2 size-4 -translate-y-1/2 text-muted-foreground"
              aria-hidden="true"
            />
            <Input
              type="search"
              value={text}
              onChange={(event) => setText(event.target.value)}
              placeholder="Nome ou CPF"
              className="h-11 pl-9 text-sm text-foreground"
            />
          </span>
        </label>
      </GlassCard>
      <FilterBar
        value={filters}
        onChange={(next) => {
          setFilters(next);
          setPage(1);
        }}
        empresaOptions={[]}
        donoOptions={[]}
        hide={["empresa", "periodo", "canal", "dono"]}
      />
      {Object.keys(counts).length > 0 ? (
        <ul className="flex flex-wrap gap-3 text-sm" aria-label="Pacientes por status">
          {CLIENT_STATUSES.filter((item) => (counts[item] ?? 0) > 0).map((item) => (
            <li key={item} className="flex items-center gap-1.5">
              <ClientStatusBadge status={item} />
              <span className="tabular-nums text-muted-foreground">
                {counts[item]} <span className="sr-only">{CLIENT_STATUS_LABEL[item]}</span>
              </span>
            </li>
          ))}
          {Object.entries(counts)
            .filter(([key, value]) => !isClientStatus(key) && value > 0)
            .map(([key, value]) => (
              <li key={key} className="flex items-center gap-1.5">
                <ClientStatusBadge status={null} />
                <span className="tabular-nums text-muted-foreground">{value}</span>
              </li>
            ))}
        </ul>
      ) : null}

      {runtime.isLoading || query.isLoading ? (
        <LoadingState rows={3} label="Carregando pacientes" />
      ) : forbidden ? (
        <EmptyState title="Sem acesso" description="Você não tem acesso à gestão da Clínica." />
      ) : query.isError ? (
        <ErrorDataState onRetry={() => void query.refetch()} />
      ) : (
        <>
          <ResponsiveTable
            caption="Pacientes da Clínica"
            columns={columns}
            rows={rows}
            getRowKey={(row) => row.client_id}
            empty={
              <EmptyState
                title="Nenhum paciente encontrado"
                description="Mude a busca ou limpe o filtro de status para ver outros pacientes."
              />
            }
          />
          {total > PAGE_SIZE ? (
            <Pagination page={page} pageSize={PAGE_SIZE} total={total} onPageChange={setPage} />
          ) : null}
        </>
      )}
    </div>
  );
}
