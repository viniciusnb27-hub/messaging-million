import {
  Activity,
  AlertTriangle,
  BellOff,
  Clock3,
  Cpu,
  ListX,
  RefreshCw,
  Server,
  Smartphone,
} from "lucide-react";
import { Button } from "@/components/ui/button";
import {
  ClevelAlertNumbersCard,
  DispatchQueueCard,
  SchedulerRobotsCard,
} from "@/components/eva/OperacaoSaudeCards";
import { GlassCard, StatusBadge } from "@/components/eva";
import { TorreControleSection } from "@/components/eva/TorreControleSection";
import { ChannelHealthSection } from "@/components/eva/ChannelHealthSection";
import {
  DirectoriaPageHeader,
  ErrorDataState,
  KpiCard,
  KpiGrid,
  LoadingState,
} from "@/components/eva/ds";
import { describeFailure } from "../../../supabase/functions/_shared/failure-messages";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import {
  useChannelHealth,
  useSystemFailures,
  useSystemHealthApps,
  useSystemHealthSnapshot,
  useTorreControle,
} from "@/hooks/useSystemHealth";
import {
  chipStatus,
  chipStatusLabel,
  clinicalSyncSummary,
  failureListStatus,
  failuresStatus,
  integrationsStatus,
  formatAge,
  releaseMismatch,
  schedulerStatus,
  SYSTEM_HEALTH_APPS,
  worstStatus,
  type HealthStatus,
} from "@/lib/eva/system-health";

const STATUS_LABEL: Record<HealthStatus, string> = {
  ok: "Normal",
  attention: "Atenção",
  critical: "Crítico",
  unknown: "Sem leitura",
};
const STATUS_TONE = {
  ok: "success",
  attention: "warning",
  critical: "danger",
  unknown: "neutral",
} as const;

function Status({ status }: { status: HealthStatus }) {
  return <StatusBadge tone={STATUS_TONE[status]}>{STATUS_LABEL[status]}</StatusBadge>;
}

function Section({
  title,
  icon,
  status,
  children,
}: {
  title: string;
  icon: React.ReactNode;
  status: HealthStatus;
  children: React.ReactNode;
}) {
  return (
    <GlassCard className="space-y-4 p-5">
      <div className="flex items-center justify-between gap-3">
        <h2 className="flex items-center gap-2 text-base font-semibold">
          {icon}
          {title}
        </h2>
        <Status status={status} />
      </div>
      {children}
    </GlassCard>
  );
}

export default function SystemHealthV11Page() {
  const runtime = useEvaV11Runtime();
  const owner = runtime.data?.ownerCLevel === true;
  const snapshot = useSystemHealthSnapshot(owner);
  const apps = useSystemHealthApps(owner);
  const failures = useSystemFailures(owner);
  const torre = useTorreControle(owner);
  const canais = useChannelHealth(owner);

  if (!runtime.isLoading && !owner) {
    return (
      <div className="space-y-6 pb-10">
        <DirectoriaPageHeader
          title="Saúde dos sistemas"
          description="Esta central mostra filas, agendador, chips e versões publicadas. Só o dono da Diretoria (EVA Flow) confirmado pelo servidor pode abrir."
        />
      </div>
    );
  }

  const data = snapshot.data;
  const probes = apps.data ?? [];
  const mismatch = releaseMismatch(probes.filter((p) => p.key === "crm" || p.key === "portal"));
  const appStatus = worstStatus([
    ...probes.filter((p) => p.httpStatus !== null || p.error).map((p) => p.status),
    ...(mismatch ? (["attention"] as const) : []),
  ]);
  const queueStatus = data ? worstStatus(data.queues.map((q) => q.status)) : "unknown";
  const chipsStatus = data ? worstStatus(data.chips.devices.map(chipStatus)) : "unknown";
  const signals = failures.data;
  const signalsStatus = signals ? failuresStatus(signals) : "unknown";
  const failureCardStatus = signals ? failureListStatus(signals) : "unknown";
  const integrationsCardStatus = signals ? integrationsStatus(signals) : "unknown";
  const overall = worstStatus([appStatus, queueStatus, chipsStatus, signalsStatus]);

  return (
    <div className="space-y-6 pb-10">
      <DirectoriaPageHeader
        eyebrow="Diretoria · Sistema EVA"
        title="Saúde dos sistemas"
        description="Um painel só com o estado de cada app, as filas, o agendador, os chips e a versão publicada. Só leitura: nada aqui envia mensagem ou muda produção."
        meta={[
          { label: "Estado geral", value: STATUS_LABEL[overall], tone: STATUS_TONE[overall] },
          {
            label: "Atualizado",
            value: data?.generatedAt ? new Date(data.generatedAt).toLocaleTimeString("pt-BR") : "—",
          },
        ]}
        actions={
          <Button
            variant="outline"
            size="sm"
            onClick={() => {
              void snapshot.refetch();
              void apps.refetch();
              void failures.refetch();
            }}
            disabled={snapshot.isFetching || apps.isFetching || failures.isFetching}
          >
            <RefreshCw className="mr-2 h-4 w-4" />
            Atualizar
          </Button>
        }
      />

      {snapshot.isLoading || failures.isLoading ? (
        <LoadingState rows={4} label="Carregando a saúde dos sistemas" />
      ) : (
        <KpiGrid>
          <KpiCard
            label="Falhas em 24 h"
            value={signals?.totals.total ?? "—"}
            helper={signals ? `${signals.totals.serverErrors} com erro 5xx` : "Sem leitura"}
            icon={ListX}
            tone={STATUS_TONE[signalsStatus]}
          />
          <KpiCard
            label="Itens atrasados nas filas"
            value={data ? data.queues.reduce((sum, q) => sum + q.stale, 0) : "—"}
            helper={data ? `${data.queues.length} filas acompanhadas` : "Sem leitura"}
            icon={Clock3}
            tone={STATUS_TONE[queueStatus]}
          />
          <KpiCard
            label="Chips conectados"
            value={data ? `${data.chips.connected}/${data.chips.total}` : "—"}
            helper={
              data
                ? `${data.chips.failing} fora do ar${data.chips.unassigned ? ` · ${data.chips.unassigned} sem empresa` : ""}`
                : "Sem leitura"
            }
            icon={Smartphone}
            tone={STATUS_TONE[chipsStatus]}
          />
          <KpiCard
            label="Apps verificados"
            value={probes.filter((p) => p.httpStatus !== null || p.error).length}
            helper={mismatch ? "CRM e portal em releases diferentes" : "Releases conferem"}
            icon={Activity}
            tone={STATUS_TONE[appStatus]}
          />
        </KpiGrid>
      )}

      {snapshot.isError ? (
        <ErrorDataState
          compact
          message={snapshot.error.message}
          onRetry={() => void snapshot.refetch()}
        />
      ) : null}

      {signals?.critical.length ? (
        <GlassCard className="space-y-2 border-destructive/40 p-5 text-sm">
          <p className="flex items-center gap-2 font-semibold">
            <AlertTriangle className="h-4 w-4" />
            Crítico agora
          </p>
          <ul className="list-disc space-y-1 pl-5">
            {signals.critical.map((item) => (
              <li key={item.key}>{item.label}</li>
            ))}
          </ul>
        </GlassCard>
      ) : null}
      {failures.isError ? (
        <ErrorDataState
          compact
          message="Não foi possível ler as falhas das últimas 24 horas. Tente atualizar a página; se continuar, avise o suporte."
          onRetry={() => void failures.refetch()}
        />
      ) : null}

      <div className="grid gap-4 xl:grid-cols-2">
        <Section
          title="Falhas nas últimas 24 h (por código)"
          icon={<ListX className="h-4 w-4" />}
          status={failureCardStatus}
        >
          {signals ? (
            <p className="text-sm">
              {signals.totals.total} falhas · {signals.totals.serverErrors} com erro 5xx ·{" "}
              {signals.totals.distinctReasons} motivos diferentes
            </p>
          ) : null}
          <ul className="max-h-72 divide-y divide-border/60 overflow-y-auto text-sm">
            {(signals?.top ?? []).map((entry) => (
              <li
                key={`${entry.fn}|${entry.event}|${entry.reasonCode}|${entry.httpStatus ?? 0}`}
                className="flex items-start justify-between gap-3 py-2"
              >
                <div className="min-w-0">
                  <p className="font-medium">
                    {describeFailure(entry.reasonCode, entry.event).texto}
                  </p>
                  {describeFailure(entry.reasonCode, entry.event).acao ? (
                    <p className="text-xs">
                      O que fazer: {describeFailure(entry.reasonCode, entry.event).acao}
                    </p>
                  ) : null}
                  <p className="truncate text-xs text-muted-foreground">
                    <code>{entry.reasonCode}</code> · {entry.fn} · {entry.event}
                    {entry.httpStatus ? ` · HTTP ${entry.httpStatus}` : ""}
                  </p>
                </div>
                <span className="shrink-0 tabular-nums">{entry.occurrences}</span>
              </li>
            ))}
          </ul>
          <p className="text-xs text-muted-foreground">
            Para ver cada ocorrência, procure o código (em cinza) no log da função. Nada aqui tem
            CPF, nome, telefone ou token.
          </p>
        </Section>

        <Section
          title="Webhook do Asaas, chips e clínica (24 h)"
          icon={<AlertTriangle className="h-4 w-4" />}
          status={integrationsCardStatus}
        >
          {signals ? (
            <ul className="divide-y divide-border/60 text-sm">
              <li className="py-2">
                <p className="font-medium">Webhook do Asaas</p>
                <p className="text-xs text-muted-foreground">
                  {signals.asaasWebhook.serverErrors24h} respostas 5xx ·{" "}
                  {signals.asaasWebhook.clientErrors24h} respostas 4xx ·{" "}
                  {signals.asaasWebhook.serverErrorsLastHour} 5xx na última hora
                  {signals.asaasWebhook.byReason.length
                    ? ` · ${signals.asaasWebhook.byReason
                        .slice(0, 3)
                        .map(
                          (r) =>
                            `${describeFailure(r.reasonCode, "asaas_webhook_rejected").texto} (${r.occurrences})`,
                        )
                        .join(", ")}`
                    : ""}
                </p>
              </li>
              <li className="py-2">
                <p className="font-medium">Filas paradas</p>
                <p className="text-xs text-muted-foreground">
                  {signals.queues.filter((q) => q.stalled).length
                    ? signals.queues
                        .filter((q) => q.stalled)
                        .map((q) => `${q.label} (${formatAge(q.oldestPendingSeconds)})`)
                        .join(" · ")
                    : "Nenhuma"}
                </p>
              </li>
              <li className="py-2">
                <p className="font-medium">Chips de agente desconectados</p>
                <p className="text-xs text-muted-foreground">
                  {signals.chips.disconnected} de {signals.chips.inScope}
                  {signals.chips.devices.length
                    ? ` · ${signals.chips.devices.map((d) => `${d.name} (${chipStatusLabel(d.status)})`).join(", ")}`
                    : ""}
                </p>
              </li>
              <li className="py-2">
                <div className="flex items-start justify-between gap-3">
                  <p className="font-medium">Conciliação financeira com a clínica (LSX)</p>
                  <Status
                    status={
                      signals.clinicalSync.escalated > 0
                        ? "critical"
                        : signals.clinicalSync.unknown > 0
                          ? "attention"
                          : "ok"
                    }
                  />
                </div>
                <p className="text-xs text-muted-foreground">{clinicalSyncSummary(signals)}</p>
              </li>
            </ul>
          ) : null}
        </Section>

        <Section
          title="Apps e release ativa"
          icon={<Server className="h-4 w-4" />}
          status={appStatus}
        >
          <ul className="divide-y divide-border/60 text-sm">
            {SYSTEM_HEALTH_APPS.map((app) => {
              const probe = probes.find((p) => p.key === app.key);
              return (
                <li key={app.key} className="flex items-start justify-between gap-3 py-2">
                  <div>
                    <p className="font-medium">{app.label}</p>
                    <p className="text-xs text-muted-foreground">
                      {app.url
                        ? probe?.release
                          ? `Release ${probe.release.slice(0, 12)}${probe.latencyMs !== null ? ` · ${probe.latencyMs} ms` : ""}`
                          : (probe?.error ?? "Verificando…")
                        : app.note}
                    </p>
                  </div>
                  {app.url ? <Status status={probe?.status ?? "unknown"} /> : null}
                </li>
              );
            })}
          </ul>
          {mismatch ? (
            <p className="text-xs text-muted-foreground">
              O CRM e o portal estão com releases diferentes. Confira o último deploy.
            </p>
          ) : null}
        </Section>

        <Section title="Filas" icon={<Clock3 className="h-4 w-4" />} status={queueStatus}>
          <ul className="divide-y divide-border/60 text-sm">
            {(data?.queues ?? []).map((queue) => (
              <li key={queue.key} className="flex items-start justify-between gap-3 py-2">
                <div>
                  <p className="font-medium">{queue.label}</p>
                  <p className="text-xs text-muted-foreground">
                    {queue.pending} na fila · {queue.stale} atrasados · mais antigo{" "}
                    {formatAge(queue.oldestAgeSeconds)}
                    {queue.escalated ? ` · ${queue.escalated} para revisão` : ""} · worker{" "}
                    {queue.worker}
                  </p>
                </div>
                <Status status={queue.status} />
              </li>
            ))}
          </ul>
        </Section>

        <Section
          title="Agendador"
          icon={<Cpu className="h-4 w-4" />}
          status={data ? schedulerStatus(data.scheduler.leases) : "unknown"}
        >
          <p className="text-xs text-muted-foreground">
            O agendador roda na VPS e guarda o próprio estado lá: o banco não recebe batimento dele.
            Falhas (<code>agendador_job_falhou</code>) ficam no log do container. Aqui aparecem só
            as rotinas que reservaram vez nos últimos 7 dias; quem mostra que ele anda são as filas
            acima, que param quando o worker falha.
          </p>
          {data && !data.scheduler.leases.length ? (
            <p className="text-sm">Nenhuma rotina reservou vez nos últimos 7 dias.</p>
          ) : null}
          <ul className="divide-y divide-border/60 text-sm">
            {(data?.scheduler.leases ?? []).map((lease) => (
              <li key={lease.job} className="flex justify-between gap-3 py-2">
                <span className="font-medium">{lease.job}</span>
                <span className="text-xs text-muted-foreground">
                  última vez há {formatAge(lease.ageSeconds)}
                </span>
              </li>
            ))}
          </ul>
        </Section>

        <DispatchQueueCard enabled={owner} empresaId={runtime.data?.empresaId ?? null} />
        <SchedulerRobotsCard enabled={owner} />
        <ClevelAlertNumbersCard enabled={owner} />

        <Section title="Chips" icon={<Smartphone className="h-4 w-4" />} status={chipsStatus}>
          {data ? (
            <p className="text-sm">
              {data.chips.connected} de {data.chips.total} conectados · {data.chips.failing} fora do
              ar · {data.chips.sentToday} de {data.chips.capacityToday} envios hoje ·{" "}
              {data.chips.nearCap} perto do teto
            </p>
          ) : null}
          <ul className="max-h-72 divide-y divide-border/60 overflow-y-auto text-sm">
            {(data?.chips.devices ?? []).map((chip) => (
              <li key={chip.id} className="flex items-center justify-between gap-3 py-2">
                <div>
                  <p className="font-medium">{chip.name}</p>
                  <p className="text-xs text-muted-foreground">
                    {chipStatusLabel(chip.status)} · {chip.sentToday}/{chip.dailyLimit} hoje
                    {chip.failureStreak ? ` · ${chip.failureStreak} falhas seguidas` : ""}
                    {chip.circuitOpen ? " · pausado" : ""}
                    {chip.unassigned ? " · sem empresa" : ""}
                  </p>
                </div>
                <Status status={chipStatus(chip)} />
              </li>
            ))}
          </ul>
        </Section>
      </div>

      <TorreControleSection data={torre.data} loading={torre.isLoading} failed={torre.isError} />

      <ChannelHealthSection data={canais.data} loading={canais.isLoading} failed={canais.isError} />

      <GlassCard className="flex items-start gap-3 p-5 text-sm">
        <BellOff className="mt-0.5 h-4 w-4 shrink-0" />
        <p>
          Alertas por WhatsApp e e-mail:{" "}
          <strong>
            {(signals?.alerts.enabled ?? data?.alerts.enabled) ? "ligados" : "desligados"}
          </strong>{" "}
          (flag <code>{data?.alerts.flag ?? "eva.system_health_alerts"}</code>). Ligar depende de
          autorização do dono.
          {signals?.alerts.open.length
            ? ` Itens críticos registrados: ${signals.alerts.open.map((o) => o.label).join("; ")}.`
            : ""}
        </p>
      </GlassCard>
    </div>
  );
}
