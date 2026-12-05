import { useState } from "react";
import { Link } from "react-router-dom";
import { AlertOctagon, AlertTriangle, Info } from "lucide-react";
import { ErrorDataState, KpiCard, KpiGrid, LoadingState } from "@/components/eva/ds";
import { EmptyState, GlassCard, PageHeader, StatusBadge } from "@/components/eva/primitives";
import { Button } from "@/components/ui/button";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { formatCents } from "@/lib/eva/agentes-unificados";
import {
  isClinicBackofficeForbidden,
  useClinicPendencies,
  type ClinicPendency,
  type ClinicPendencySeverity,
} from "@/lib/eva/clinic-backoffice";

const SEVERITY_LABEL: Record<ClinicPendencySeverity, string> = {
  critical: "Crítica",
  high: "Alta",
  medium: "Média",
};

const SEVERITY_TONE = { critical: "danger", high: "warning", medium: "info" } as const;

type Filter = ClinicPendencySeverity | "all";

const FILTERS: { value: Filter; label: string }[] = [
  { value: "all", label: "Todas" },
  { value: "critical", label: "Críticas" },
  { value: "high", label: "Altas" },
  { value: "medium", label: "Médias" },
];

/** Idade em português a partir das horas: "menos de 1 hora", "5 horas", "3 dias". */
function pendencyAge(hours: number) {
  if (!Number.isFinite(hours) || hours < 1) return "menos de 1 hora";
  const whole = Math.floor(hours);
  if (whole < 24) return whole === 1 ? "1 hora" : `${whole} horas`;
  const days = Math.floor(whole / 24);
  return days === 1 ? "1 dia" : `${days} dias`;
}

function PendencyCard({ item }: { item: ClinicPendency }) {
  return (
    <GlassCard className="space-y-3 p-4">
      <div className="flex items-start justify-between gap-3">
        <h3 className="min-w-0 break-words text-sm font-semibold">{item.title}</h3>
        <StatusBadge tone={SEVERITY_TONE[item.severity]}>
          {SEVERITY_LABEL[item.severity]}
        </StatusBadge>
      </div>
      <dl className="grid grid-cols-2 gap-3 text-sm">
        <div className="col-span-2 min-w-0">
          <dt className="text-xs text-muted-foreground">Cliente</dt>
          <dd className="break-words">{item.client_label ?? "sem cliente vinculado"}</dd>
        </div>
        <div>
          <dt className="text-xs text-muted-foreground">Valor</dt>
          <dd>{item.amount_cents === null ? "sem dado" : formatCents(item.amount_cents)}</dd>
        </div>
        <div>
          <dt className="text-xs text-muted-foreground">Aberta há</dt>
          <dd>{pendencyAge(item.age_hours)}</dd>
        </div>
      </dl>
      {item.action_href ? (
        <Button asChild variant="outline" className="min-h-11 w-full sm:w-auto">
          {item.action_href.startsWith("/") ? (
            <Link to={item.action_href}>Resolver</Link>
          ) : (
            <a href={item.action_href} target="_blank" rel="noreferrer">
              Resolver
            </a>
          )}
        </Button>
      ) : null}
    </GlassCard>
  );
}

export default function PendenciesTab() {
  const runtime = useEvaV11Runtime();
  const empresaId = runtime.data?.empresaId ?? null;
  const query = useClinicPendencies(empresaId);
  const [filter, setFilter] = useState<Filter>("all");

  const items = query.data?.items ?? [];
  const counts = query.data?.by_severity;
  const visible = filter === "all" ? items : items.filter((item) => item.severity === filter);
  const forbidden = query.isError && isClinicBackofficeForbidden(query.error);

  return (
    <div className="space-y-6">
      <PageHeader
        eyebrow="Gestão da Clínica"
        title="Pendências"
        description="O que precisa de atenção na Clínica, das mais graves para as mais leves. Só leitura."
      />

      {runtime.isLoading || query.isLoading ? (
        <LoadingState rows={3} label="Carregando pendências" />
      ) : forbidden ? (
        <EmptyState title="Sem acesso" description="Você não tem acesso à gestão da Clínica." />
      ) : query.isError ? (
        <ErrorDataState onRetry={() => void query.refetch()} />
      ) : (
        <>
          <KpiGrid>
            <KpiCard
              label="Críticas"
              value={counts?.critical ?? 0}
              icon={AlertOctagon}
              tone="danger"
            />
            <KpiCard label="Altas" value={counts?.high ?? 0} icon={AlertTriangle} tone="warning" />
            <KpiCard label="Médias" value={counts?.medium ?? 0} icon={Info} tone="info" />
          </KpiGrid>

          <div className="flex flex-wrap gap-2" role="group" aria-label="Filtrar por gravidade">
            {FILTERS.map((option) => (
              <Button
                key={option.value}
                type="button"
                variant={filter === option.value ? "default" : "outline"}
                aria-pressed={filter === option.value}
                className="min-h-11"
                onClick={() => setFilter(option.value)}
              >
                {option.label}
              </Button>
            ))}
          </div>

          {visible.length === 0 ? (
            <EmptyState
              title="Nenhuma pendência"
              description={
                items.length === 0
                  ? "A Clínica está em dia."
                  : "Não há pendências com essa gravidade. Escolha outra para ver as demais."
              }
            />
          ) : (
            <ul className="grid gap-3 md:grid-cols-2 xl:grid-cols-3" aria-label="Pendências">
              {visible.map((item) => (
                <li key={item.id} className="min-w-0">
                  <PendencyCard item={item} />
                </li>
              ))}
            </ul>
          )}
        </>
      )}
    </div>
  );
}
