import { ErrorDataState, LoadingState } from "@/components/eva/ds";
import { EmptyState, GlassCard, PageHeader, StatusBadge } from "@/components/eva/primitives";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import {
  isClinicBackofficeForbidden,
  useClinicLsxHealth,
  type ClinicJobHealth,
} from "@/lib/eva/clinic-backoffice";
import {
  NO_DATA,
  formatDateTime,
  type Tone,
} from "@/components/eva/mobipedidos-gestao/StoreFormat";

type Level = { tone: Tone; label: string };

const NO_DATA_LEVEL: Level = { tone: "neutral", label: NO_DATA };

function jobLevel(job: ClinicJobHealth | null): Level {
  if (!job) return NO_DATA_LEVEL;
  if (job.failed > 0) return { tone: "danger", label: "Crítico" };
  if (job.pending > 0) return { tone: "warning", label: "Atenção" };
  return { tone: "success", label: "Em dia" };
}

function countLevel(count: number | null | undefined): Level {
  if (count === null || count === undefined) return NO_DATA_LEVEL;
  return count > 0 ? { tone: "warning", label: "Atenção" } : { tone: "success", label: "Em dia" };
}

function value(count: number | null | undefined) {
  return count === null || count === undefined ? NO_DATA : count;
}

function Stat({ label, value: shown }: { label: string; value: React.ReactNode }) {
  return (
    <div className="min-w-0">
      <p className="text-3xl font-semibold tracking-[-0.04em] text-foreground">{shown}</p>
      <p className="text-xs text-muted-foreground">{label}</p>
    </div>
  );
}

function Panel({
  title,
  level,
  children,
  note,
}: {
  title: string;
  level: Level;
  children: React.ReactNode;
  note?: string;
}) {
  return (
    <GlassCard as="article" className="space-y-4 p-4 sm:p-5">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <h2 className="text-base font-semibold text-foreground">{title}</h2>
        <StatusBadge tone={level.tone}>{level.label}</StatusBadge>
      </div>
      <div className="grid grid-cols-2 gap-4">{children}</div>
      {note ? <p className="text-xs text-muted-foreground">{note}</p> : null}
    </GlassCard>
  );
}

function JobPanel({
  title,
  job,
  note,
}: {
  title: string;
  job: ClinicJobHealth | null;
  note: string;
}) {
  return (
    <Panel title={title} level={jobLevel(job)} note={note}>
      <Stat label="Pendentes" value={value(job?.pending)} />
      <Stat label="Falhas" value={value(job?.failed)} />
    </Panel>
  );
}

export default function LsxTab() {
  const runtime = useEvaV11Runtime();
  const query = useClinicLsxHealth(runtime.data?.empresaId);

  let body: React.ReactNode;
  if (runtime.isLoading || query.isLoading) {
    body = <LoadingState rows={3} label="Carregando a saúde da LSX" />;
  } else if (query.isError && isClinicBackofficeForbidden(query.error)) {
    body = <EmptyState title="Sem acesso" description="Você não tem acesso à gestão da Clínica." />;
  } else if (query.isError) {
    body = <ErrorDataState onRetry={() => void query.refetch()} />;
  } else if (!query.data) {
    body = (
      <EmptyState
        title="Sem dados da LSX"
        description="A integração ainda não devolveu informações. Tente de novo em instantes."
      />
    );
  } else {
    const health = query.data;
    const imported = health.import;
    const syncs = health.financial_syncs;
    body = (
      <div className="grid gap-4 lg:grid-cols-3">
        <Panel
          title="Importação"
          level={
            !imported
              ? NO_DATA_LEVEL
              : (imported.failed ?? 0) > 0
                ? { tone: "danger", label: "Crítico" }
                : (imported.pending ?? 0) > 0
                  ? { tone: "warning", label: "Atenção" }
                  : { tone: "success", label: "Em dia" }
          }
          note={`Última execução: ${formatDateTime(imported?.last_run_at)}.`}
        >
          <Stat label="Importados" value={value(imported?.imported)} />
          <Stat label="Pendentes" value={value(imported?.pending)} />
          <Stat label="Falhas" value={value(imported?.failed)} />
        </Panel>
        <JobPanel
          title="Espelho do perfil"
          job={health.profile_mirror}
          note="Atenção: algum pendente. Crítico: qualquer falha."
        />
        <JobPanel
          title="Cadastro na LSX"
          job={health.cadastro}
          note="Atenção: algum pendente. Crítico: qualquer falha."
        />
        <JobPanel
          title="Cortesia"
          job={health.courtesy}
          note="Atenção: algum pendente. Crítico: qualquer falha."
        />
        <Panel
          title="Sincronizações sem resposta"
          level={countLevel(syncs?.unknown)}
          note="Atenção: qualquer sincronização financeira sem resposta da LSX."
        >
          <Stat label="Sem resposta" value={value(syncs?.unknown)} />
          <Stat label="Mais antiga" value={formatDateTime(syncs?.oldest_unknown_at)} />
        </Panel>
        <Panel
          title="Cadastros duplicados"
          level={countLevel(health.duplicates)}
          note="Atenção: qualquer duplicado encontrado."
        >
          <Stat label="Duplicados" value={value(health.duplicates)} />
        </Panel>
        <Panel
          title="Último retorno da LSX"
          level={health.last_webhook_at ? { tone: "info", label: "Recebido" } : NO_DATA_LEVEL}
        >
          <Stat label="Recebido em" value={formatDateTime(health.last_webhook_at)} />
        </Panel>
      </div>
    );
  }

  return (
    <div className="space-y-6">
      <PageHeader
        eyebrow="Gestão da Clínica"
        title="Saúde da LSX"
        description={
          query.data?.generated_at
            ? `Atualizado em ${formatDateTime(query.data.generated_at)}.`
            : "Importação, espelho, cadastro, cortesia e sincronizações com a LSX."
        }
      />
      {body}
    </div>
  );
}
