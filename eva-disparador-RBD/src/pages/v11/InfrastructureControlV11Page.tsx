import {
  Activity,
  AlertTriangle,
  Cpu,
  HardDrive,
  Network,
  Server,
  ShieldCheck,
} from "lucide-react";
import { useEffect, useState } from "react";
import { GlassCard, MetricCard, PageHeader, StatusBadge } from "@/components/eva";
import type {
  InfraObservationState,
  InfraRawServerObservation,
  InfraServerSummary,
} from "@/lib/eva/infrastructure/contracts";
import type { InfraControlSnapshot } from "@/lib/eva/infrastructure/adapters";
import { INFRA_DEMO_NODES } from "@/lib/eva/infrastructure/fixtures";
import { fetchInfrastructureControlSnapshot } from "@/lib/eva/infrastructure/client";
import { normalizeInfraServerObservation } from "@/lib/eva/infrastructure/normalization";
import { evaluateInfraAlerts, recommendInfraCapacity } from "@/lib/eva/infrastructure/rules";

type DemoService = { name: string; nodeId: string; state: InfraObservationState; reason: string };

const DEMO_SERVICES: readonly DemoService[] = [
  { name: "EVA runtime", nodeId: "eva-vps", state: "HEALTHY", reason: "fixture read-only" },
  { name: "LLM runtime", nodeId: "llm-vps", state: "HEALTHY", reason: "fixture read-only" },
];

function tone(state: InfraObservationState) {
  if (state === "HEALTHY") return "success" as const;
  if (state === "DEGRADED" || state === "STALE") return "warning" as const;
  if (state === "UNAVAILABLE") return "danger" as const;
  return "neutral" as const;
}

function percent(value: number | null) {
  return value == null ? "N/D" : `${value.toFixed(0)}%`;
}

function bytesPerSecond(value: number | null) {
  return value == null ? "N/D" : `${value.toFixed(2)} Mbps`;
}

function freshness(value: number | null) {
  return value == null ? "sem observação" : `${Math.floor(value)}s atrás`;
}

function NodeCard({ node }: { node: InfraServerSummary }) {
  const alerts = evaluateInfraAlerts({ server: node });
  const capacity = recommendInfraCapacity({ server: node })[0];
  return (
    <article data-testid={`infra-node-${node.serverId}`}>
      <GlassCard className="p-5">
        <div className="flex flex-wrap items-start justify-between gap-3">
          <div>
            <div className="flex items-center gap-2">
              <Server className="size-5 text-primary" aria-hidden="true" />
              <h2 className="font-semibold">{node.displayName}</h2>
            </div>
            <p className="mt-1 text-xs text-muted-foreground">
              {node.role} · {freshness(node.freshnessSeconds)}
            </p>
          </div>
          <StatusBadge tone={tone(node.state)}>{node.state}</StatusBadge>
        </div>

        <dl className="mt-5 grid grid-cols-2 gap-x-4 gap-y-3 text-sm sm:grid-cols-3">
          <Metric label="CPU" value={percent(node.cpuUtilizationPct)} />
          <Metric label="RAM" value={percent(node.memoryUtilizationPct)} />
          <Metric label="Swap" value={percent(node.swapUtilizationPct)} />
          <Metric label="Disco" value={percent(node.storageUtilizationPct)} />
          <Metric label="RX" value={bytesPerSecond(node.rxMbps)} />
          <Metric label="TX" value={bytesPerSecond(node.txMbps)} />
        </dl>

        <div className="mt-5 border-t border-border/60 pt-4 text-xs">
          <p className="font-medium text-foreground">Capacidade: {capacity?.state ?? "N/D"}</p>
          <p className="mt-1 leading-5 text-muted-foreground">{capacity?.humanSummary}</p>
          {alerts.length ? (
            <p className="mt-2 font-medium text-warning dark:text-warning">
              {alerts.length} alerta(s): {alerts.map((item) => item.reasonCode).join(", ")}
            </p>
          ) : (
            <p className="mt-2 text-muted-foreground">
              Sem alerta determinístico no fixture atual.
            </p>
          )}
        </div>
      </GlassCard>
    </article>
  );
}

function Metric({ label, value }: { label: string; value: string }) {
  return (
    <div>
      <dt className="text-xs text-muted-foreground">{label}</dt>
      <dd className="mt-0.5 font-medium">{value}</dd>
    </div>
  );
}

export default function InfrastructureControlV11Page({
  observations,
  nowMs = Date.parse("2026-08-30T12:00:30.000Z"),
}: {
  observations?: readonly InfraRawServerObservation[];
  nowMs?: number;
}) {
  const [snapshot, setSnapshot] = useState<InfraControlSnapshot | null>(null);
  useEffect(() => {
    if (observations) return;
    void fetchInfrastructureControlSnapshot()
      .then(setSnapshot)
      .catch(() => undefined);
  }, [observations]);
  const source = observations ? "LOCAL_DEMO" : (snapshot?.source ?? "LOCAL_DEMO");
  const nodes = observations
    ? observations.map((node) => normalizeInfraServerObservation(node, nowMs))
    : (snapshot?.nodes ??
      INFRA_DEMO_NODES.map((node) => normalizeInfraServerObservation(node, nowMs)));
  const online = nodes.filter((node) => node.state === "HEALTHY").length;
  const alerts = nodes.flatMap((node) => evaluateInfraAlerts({ server: node }));

  return (
    <div className="space-y-6 pb-10" data-testid="infrastructure-control-page">
      <PageHeader
        eyebrow="EVA · Sistema · Infraestrutura"
        title="Infraestrutura e LLM"
        description="Visão local DEMO e estritamente read-only. Nenhuma credencial, SSH, coleta remota, comando de servidor ou efeito externo é executado nesta tela."
        meta={[
          { label: "Fonte", value: source === "LOCAL_DEMO" ? "DEMO_DATA" : source, tone: "info" },
          { label: "Modo", value: "READ_ONLY", tone: "neutral" },
          { label: "Efeitos externos", value: "false", tone: "success" },
        ]}
      />

      <section aria-label="Resumo da infraestrutura" className="grid gap-4 md:grid-cols-3">
        <MetricCard
          label="Nós observados"
          value={`${online}/${nodes.length}`}
          helper="Fixtures locais; não representam health real."
          icon={Server}
          tone="neutral"
        />
        <MetricCard
          label="Alertas ativos"
          value={alerts.length}
          helper="Derivados por regras determinísticas locais."
          icon={AlertTriangle}
          tone={alerts.length ? "warning" : "success"}
        />
        <MetricCard
          label="Ações externas"
          value="Desligadas"
          helper="externalEffects=false"
          icon={ShieldCheck}
          tone="success"
        />
      </section>

      <section aria-label="Link EVA para LLM">
        <GlassCard className="flex flex-col gap-3 p-5 sm:flex-row sm:items-center sm:justify-between">
          <div className="flex items-center gap-3">
            <Network className="size-5 text-primary" aria-hidden="true" />
            <div>
              <h2 className="font-semibold">EVA → LLM</h2>
              <p className="text-sm text-muted-foreground">
                Link demonstrativo; sonda de aplicação ainda não conectada.
              </p>
            </div>
          </div>
          <StatusBadge tone="neutral">UNKNOWN · DEMO</StatusBadge>
        </GlassCard>
      </section>

      <section aria-label="Nós de infraestrutura" className="grid gap-5 xl:grid-cols-2">
        {nodes.map((node) => (
          <NodeCard key={node.serverId} node={node} />
        ))}
      </section>

      <section className="grid gap-5 lg:grid-cols-2">
        <GlassCard className="p-5" aria-label="Serviços">
          <div className="flex items-center gap-2">
            <Activity className="size-5 text-primary" aria-hidden="true" />
            <h2 className="font-semibold">Serviços</h2>
          </div>
          <div className="mt-4 space-y-3">
            {DEMO_SERVICES.map((service) => (
              <div
                key={service.name}
                className="flex items-center justify-between gap-3 rounded-xl border border-border/60 px-3 py-2"
              >
                <div>
                  <p className="text-sm font-medium">{service.name}</p>
                  <p className="text-xs text-muted-foreground">
                    {service.nodeId} · {service.reason}
                  </p>
                </div>
                <StatusBadge tone={tone(service.state)}>{service.state}</StatusBadge>
              </div>
            ))}
          </div>
        </GlassCard>
        <GlassCard className="p-5" aria-label="Cobertura de métricas">
          <div className="flex items-center gap-2">
            <Cpu className="size-5 text-primary" aria-hidden="true" />
            <h2 className="font-semibold">Cobertura</h2>
          </div>
          <p className="mt-3 text-sm leading-6 text-muted-foreground">
            CPU, RAM, swap, disco e rede aparecem somente a partir de fixtures locais. Histórico,
            GPU, fila, tokens e disco I/O permanecem UNKNOWN até uma integração privada autorizada.
          </p>
          <div className="mt-4 flex items-center gap-2 text-sm text-muted-foreground">
            <HardDrive className="size-4" aria-hidden="true" />
            Não disponível não é zero.
          </div>
        </GlassCard>
      </section>
    </div>
  );
}
