import { useMemo, useState } from "react";
import {
  Activity,
  AlertTriangle,
  BrainCircuit,
  Boxes,
  CircleDot,
  Clock3,
  Cpu,
  Database,
  Eye,
  GitBranch,
  Network,
  Radio,
  RefreshCw,
  Send,
  ServerCog,
  Sparkles,
  UserRoundCheck,
  UsersRound,
  WalletCards,
  Workflow,
} from "lucide-react";
import { Button } from "@/components/ui/button";
import { GlassCard, PageHeader, StatusBadge } from "@/components/eva";
import {
  useEvaLiveMap,
  useEvaLiveMapTrace,
  type EvaLiveMapHealth,
  type EvaLiveMapTrace,
} from "@/hooks/useEvaLiveMap";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { hasEvaV11Capability, hasEvaV11Flag } from "@/lib/eva/v11/runtime";
import { cn } from "@/lib/utils";

type LiveMapMode =
  | "LIVE"
  | "Comercial"
  | "Financeiro"
  | "Inteligência"
  | "Tecnologia"
  | "Problemas";
type MapView = "2D" | "3D";

const MODES: LiveMapMode[] = [
  "LIVE",
  "Comercial",
  "Financeiro",
  "Inteligência",
  "Tecnologia",
  "Problemas",
];
const RINGS = [
  { key: "perception", label: "Percepção", icon: Eye },
  { key: "context", label: "Contexto", icon: Network },
  { key: "reasoning", label: "Raciocínio", icon: BrainCircuit },
  { key: "decision", label: "Decisão", icon: Workflow },
  { key: "action", label: "Ação", icon: Send },
] as const;

const healthTone = (state: EvaLiveMapHealth) =>
  state === "healthy"
    ? "success"
    : state === "degraded"
      ? "warning"
      : state === "error"
        ? "danger"
        : "neutral";
const healthDot = (state: EvaLiveMapHealth) =>
  state === "healthy"
    ? "bg-success"
    : state === "degraded"
      ? "bg-warning"
      : state === "error"
        ? "bg-destructive"
        : "bg-muted-foreground";
const formatLatency = (value: number | null) => (value == null ? "—" : `${Math.round(value)} ms`);
const formatDate = (value: string | null) =>
  value
    ? new Intl.DateTimeFormat("pt-BR", {
        hour: "2-digit",
        minute: "2-digit",
        second: "2-digit",
      }).format(new Date(value))
    : "—";

type MapComponent = ReturnType<typeof useEvaLiveMap>["snapshot"]["components"][number];
type MapConnection = ReturnType<typeof useEvaLiveMap>["snapshot"]["connections"][number];

const MAP_POSITIONS: Record<string, { x: number; y: number }> = {
  "channel.whatsapp.evolution": { x: 8, y: 48 },
  "data.supabase": { x: 28, y: 22 },
  "queue.agent_messages": { x: 45, y: 13 },
  "eden.knowledge": { x: 55, y: 32 },
  "ai.llm.private": { x: 76, y: 33 },
  "ai.mcp": { x: 68, y: 13 },
  // Keep EVA on the transform origin: the shared 3D scene can precess without
  // making the operating core drift away from the centre of the constellation.
  "eva.core": { x: 50, y: 50 },
  "worker.agent_messages": { x: 73, y: 68 },
  "worker.voice_transcription": { x: 18, y: 72 },
  "worker.blast": { x: 85, y: 60 },
  "finance.asaas": { x: 89, y: 84 },
  "product.mobimedical": { x: 50, y: 88 },
  "product.mobipedidos": { x: 31, y: 87 },
  "product.academy": { x: 25, y: 40 },
  "crm.lead_intake": { x: 8, y: 63 },
  "crm.leads": { x: 27, y: 61 },
  "crm.pipeline": { x: 35, y: 76 },
  "crm.commercial.routing": { x: 52, y: 81 },
  "erp.crm.outbox": { x: 68, y: 83 },
  "customer.lifecycle": { x: 83, y: 91 },
  "finance.customers": { x: 83, y: 68 },
  "finance.contracts": { x: 92, y: 76 },
  "finance.installments": { x: 91, y: 88 },
  "finance.payments": { x: 75, y: 94 },
  "finance.receivables": { x: 58, y: 95 },
  "finance.cash": { x: 42, y: 94 },
  "finance.approvals": { x: 91, y: 57 },
  "finance.commissions": { x: 28, y: 92 },
  "infra.vps.eva": { x: 62, y: 93 },
  "infra.vps.llm": { x: 91, y: 16 },
};

const fallbackPosition = (index: number) => ({
  x: 12 + ((index * 19) % 76),
  y: 16 + ((index * 29) % 70),
});

const isCommercialNode = (key: string) =>
  key.startsWith("crm.") || key === "erp.crm.outbox" || key === "customer.lifecycle";
const isFinancialNode = (key: string) => key.startsWith("finance.");
const nodeAccent = (key: string) =>
  isFinancialNode(key)
    ? "border-success/55 bg-success/10 shadow-[0_0_20px_rgba(52,211,153,.38)]"
    : isCommercialNode(key)
      ? "border-cyan-200/60 bg-cyan-400/10 shadow-[0_0_20px_rgba(34,211,238,.4)]"
      : "border-cyan-200/45 shadow-[0_0_20px_rgba(56,189,248,.36)]";
const edgeAccent = (sourceKey: string, targetKey: string, health: EvaLiveMapHealth) =>
  health === "error"
    ? "#fb7185"
    : health === "degraded"
      ? "#fbbf24"
      : isFinancialNode(sourceKey) || isFinancialNode(targetKey)
        ? "#34d399"
        : isCommercialNode(sourceKey) || isCommercialNode(targetKey)
          ? "#22d3ee"
          : "#38bdf8";

function NeuralMap({
  components,
  connections,
  focusedComponentIds,
  mode,
  view,
}: {
  components: MapComponent[];
  connections: MapConnection[];
  focusedComponentIds: Set<string>;
  mode: LiveMapMode;
  view: MapView;
}) {
  const componentById = new Map(components.map((component) => [component.id, component]));
  const core = components.find((component) => component.componentKey === "eva.core");
  const is3d = view === "3D";
  return (
    <div className="relative mx-auto min-h-[31rem] w-full overflow-hidden rounded-[2rem] border border-cyan-300/20 bg-[#05111f] shadow-[inset_0_0_84px_rgba(14,165,233,.12)] [perspective:1100px] sm:min-h-[38rem]">
      <style>{`@keyframes eva-neural-flow { to { stroke-dashoffset: -32; } } @keyframes eva-neural-node { 0%,100% { box-shadow: 0 0 0 0 rgba(34,211,238,.14),0 0 18px rgba(34,211,238,.3); } 50% { box-shadow: 0 0 0 8px rgba(34,211,238,0),0 0 28px rgba(34,211,238,.65); } } @keyframes eva-neural-heartbeat { 0%,100% { transform: scale(.9); opacity:.28; } 45% { transform: scale(1.22); opacity:.05; } 70% { transform: scale(1.42); opacity:0; } } @keyframes eva-neural-orbit { to { transform: rotateX(63deg) rotateZ(360deg); } } @keyframes eva-neural-scene { 0%,100% { transform: rotateX(16deg) rotateY(-6deg) rotateZ(-2deg) scale(.94); } 50% { transform: rotateX(19deg) rotateY(6deg) rotateZ(2deg) scale(.94); } } @media (prefers-reduced-motion: reduce) { .eva-neural-flow, .eva-neural-node, .eva-neural-heartbeat, .eva-neural-orbit, .eva-neural-scene { animation: none !important; } }`}</style>
      <div
        className={cn(
          "absolute inset-0 opacity-70 [background-image:radial-gradient(rgba(125,211,252,.15)_1px,transparent_1px),linear-gradient(rgba(125,211,252,.035)_1px,transparent_1px),linear-gradient(90deg,rgba(125,211,252,.035)_1px,transparent_1px)] [background-size:18px_18px,42px_42px,42px_42px]",
          is3d && "opacity-35",
        )}
      />
      {[72, 59, 46, 34, 23].map((size, index) => (
        <div
          key={size}
          className={cn(
            "absolute left-1/2 top-1/2 -translate-x-1/2 -translate-y-1/2 rounded-full border border-cyan-300/10",
            is3d &&
              "eva-neural-orbit [transform:rotateX(63deg)] [animation:eva-neural-orbit_22s_linear_infinite]",
          )}
          style={{
            width: `${size}%`,
            height: `${size}%`,
            animationDelay: `${index * -4}s`,
            animationDuration: `${20 + index * 5}s`,
          }}
        />
      ))}
      <div className="absolute left-4 top-4 z-20 flex items-center gap-2 rounded-full border border-cyan-200/15 bg-foreground/70 px-3 py-1.5 text-[10px] font-medium uppercase tracking-[.16em] text-cyan-100 backdrop-blur">
        <Radio className="size-3 animate-pulse text-cyan-300 motion-reduce:animate-none" /> malha
        neural · {mode} · {view}
      </div>
      {/* A single transformed scene keeps each node and its SVG edge in the
          exact same coordinate plane while the constellation precesses. */}
      <div
        className={cn(
          "absolute inset-0 origin-center [transform-style:preserve-3d]",
          is3d && "eva-neural-scene [animation:eva-neural-scene_18s_ease-in-out_infinite]",
        )}
      >
        <svg
          className="absolute inset-0 size-full"
          viewBox="0 0 100 100"
          preserveAspectRatio="none"
          aria-hidden="true"
        >
          {connections.map((connection) => {
            const source = componentById.get(connection.sourceId);
            const target = componentById.get(connection.targetId);
            if (!source || !target) return null;
            const sourcePosition =
              MAP_POSITIONS[source.componentKey] ?? fallbackPosition(components.indexOf(source));
            const targetPosition =
              MAP_POSITIONS[target.componentKey] ?? fallbackPosition(components.indexOf(target));
            const active = focusedComponentIds.has(source.id) && focusedComponentIds.has(target.id);
            const accent = edgeAccent(source.componentKey, target.componentKey, connection.health);
            const path = `M ${sourcePosition.x} ${sourcePosition.y} L ${targetPosition.x} ${targetPosition.y}`;
            return (
              <g key={connection.id} className="pointer-events-none">
                <line
                  x1={sourcePosition.x}
                  y1={sourcePosition.y}
                  x2={targetPosition.x}
                  y2={targetPosition.y}
                  className={cn(
                    "eva-neural-flow transition-opacity duration-500",
                    active ? "opacity-90" : "opacity-15",
                  )}
                  stroke={accent}
                  strokeWidth="0.34"
                  strokeDasharray="2 2"
                  style={{ animation: "eva-neural-flow 1.2s linear infinite" }}
                />
                {active ? (
                  <>
                    <circle r="0.68" fill={accent} className="motion-reduce:hidden">
                      <animateMotion dur="2.2s" repeatCount="indefinite" path={path} />
                    </circle>
                    <circle r="0.38" fill="#e0f2fe" className="motion-reduce:hidden">
                      <animateMotion
                        begin="1.05s"
                        dur="2.2s"
                        repeatCount="indefinite"
                        path={path}
                      />
                    </circle>
                  </>
                ) : null}
              </g>
            );
          })}
        </svg>
        {components.map((component, index) => {
          const position = MAP_POSITIONS[component.componentKey] ?? fallbackPosition(index);
          const isCore = component.componentKey === "eva.core";
          const isActive = focusedComponentIds.has(component.id);
          return (
            <div
              key={component.id}
              className="absolute z-10 -translate-x-1/2 -translate-y-1/2"
              style={{ left: `${position.x}%`, top: `${position.y}%` }}
            >
              <div className="[transform-style:preserve-3d]">
                <div
                  className={cn(
                    "eva-neural-node group grid place-items-center rounded-full border bg-foreground/85 text-center backdrop-blur transition-all duration-500",
                    isCore
                      ? "relative size-24 border-cyan-100/60 bg-cyan-400/20 shadow-[0_0_68px_rgba(34,211,238,.38)]"
                      : cn("size-8", nodeAccent(component.componentKey)),
                    isActive ? "opacity-100" : "opacity-30 grayscale",
                  )}
                  style={{
                    animation:
                      !is3d && isActive
                        ? `eva-neural-node 2.4s ease-in-out ${index * 100}ms infinite`
                        : undefined,
                  }}
                  title={`${component.name} · ${component.health}`}
                >
                  {isCore ? (
                    <>
                      <span className="pointer-events-none absolute inset-0 rounded-full border border-cyan-200/70 [animation:eva-neural-heartbeat_2.8s_ease-out_infinite] motion-reduce:animate-none" />
                      <div className="relative z-10">
                        <Sparkles className="mx-auto size-5 text-cyan-50" />
                        <p className="mt-1 text-sm font-black tracking-[.18em] text-cyan-50">EVA</p>
                        <p className="text-[7px] uppercase tracking-[.14em] text-cyan-100/75">
                          autonomia governada
                        </p>
                      </div>
                    </>
                  ) : (
                    <span className={cn("size-2.5 rounded-full", healthDot(component.health))} />
                  )}
                </div>
                {!isCore ? (
                  <p className="mt-1 max-w-20 -translate-x-1/2 text-center text-[8px] font-semibold leading-tight text-cyan-50/90 sm:max-w-28 sm:text-[9px]">
                    {component.name}
                  </p>
                ) : null}
              </div>
            </div>
          );
        })}
      </div>
      {!core ? (
        <div className="absolute left-1/2 top-1/2 z-20 -translate-x-1/2 -translate-y-1/2 text-center text-sm text-cyan-100">
          Aguardando núcleo EVA
        </div>
      ) : null}
    </div>
  );
}

function CommercialLifecycle() {
  const steps = [
    { label: "Entrada", detail: "canal / intenção", icon: Radio },
    { label: "CRM Lead", detail: "registro canônico", icon: Database },
    { label: "Comercial", detail: "qualificação humana", icon: UsersRound },
    { label: "Cliente", detail: "relação ativa", icon: UserRoundCheck },
  ];
  return (
    <div className="grid gap-2 sm:grid-cols-4">
      {steps.map((step, index) => {
        const Icon = step.icon;
        return (
          <div
            key={step.label}
            className="relative rounded-xl border border-cyan-200/15 bg-foreground/40 p-3"
          >
            {index < steps.length - 1 ? (
              <GitBranch className="absolute -right-3 top-1/2 z-10 hidden size-5 -translate-y-1/2 text-cyan-300 sm:block" />
            ) : null}
            <Icon className="size-4 text-cyan-300" />
            <p className="mt-2 text-xs font-semibold text-cyan-50">{step.label}</p>
            <p className="mt-1 text-[10px] text-muted-foreground">{step.detail}</p>
          </div>
        );
      })}
    </div>
  );
}

function FinancialLifecycle() {
  const steps = [
    { label: "Cliente", detail: "identidade financeira", icon: UserRoundCheck },
    { label: "Contrato", detail: "relação governada", icon: GitBranch },
    { label: "Parcelas", detail: "agenda de cobrança", icon: Workflow },
    { label: "Recebível", detail: "pós-confirmação", icon: WalletCards },
  ];
  return (
    <div className="grid gap-2 sm:grid-cols-4">
      {steps.map((step, index) => {
        const Icon = step.icon;
        return (
          <div
            key={step.label}
            className="relative rounded-xl border border-success/15 bg-success/[.035] p-3"
          >
            {index < steps.length - 1 ? (
              <GitBranch className="absolute -right-3 top-1/2 z-10 hidden size-5 -translate-y-1/2 text-success sm:block" />
            ) : null}
            <Icon className="size-4 text-success" />
            <p className="mt-2 text-xs font-semibold text-success">{step.label}</p>
            <p className="mt-1 text-[10px] text-muted-foreground">{step.detail}</p>
          </div>
        );
      })}
    </div>
  );
}

function InfrastructureRack({ components }: { components: MapComponent[] }) {
  const servers = components.filter(
    (component) =>
      component.componentKey === "infra.vps.eva" || component.componentKey === "infra.vps.llm",
  );
  return (
    <div className="grid gap-2 sm:grid-cols-2">
      {servers.map((server) => (
        <div
          key={server.id}
          className="flex items-center gap-3 rounded-xl border border-info/20 bg-info/5 px-3 py-2.5"
        >
          <Cpu className="size-5 text-info" />
          <div className="min-w-0 flex-1">
            <p className="text-sm font-semibold">{server.name}</p>
            <p className="text-[10px] uppercase tracking-[.12em] text-muted-foreground">
              {server.runtimeLocation ?? "infraestrutura"} · {server.health}
            </p>
          </div>
          <span className={cn("size-2.5 rounded-full", healthDot(server.health))} />
        </div>
      ))}
    </div>
  );
}

function TraceInspector({ trace }: { trace: EvaLiveMapTrace | null }) {
  if (!trace)
    return (
      <p className="text-sm text-muted-foreground">
        Ainda não há trace seguro disponível para inspeção.
      </p>
    );
  return (
    <div className="space-y-3">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <code className="rounded bg-muted px-2 py-1 text-xs">{trace.id}</code>
        <StatusBadge
          tone={trace.status === "error" ? "danger" : trace.status === "ok" ? "success" : "info"}
        >
          {trace.status}
        </StatusBadge>
      </div>
      <div className="space-y-2">
        {trace.spans.map((span, index) => (
          <div
            key={span.id || `${span.name}-${index}`}
            className="flex items-center gap-3 rounded-xl border border-border/70 bg-background/35 px-3 py-2"
          >
            <span
              className={cn(
                "size-2 rounded-full",
                span.status === "error"
                  ? "bg-destructive"
                  : span.status === "ok"
                    ? "bg-success"
                    : "bg-info",
              )}
            />
            <span className="min-w-0 flex-1 truncate text-sm">{span.name}</span>
            <span className="text-xs text-muted-foreground">{formatLatency(span.durationMs)}</span>
          </div>
        ))}
      </div>
      <p className="text-xs text-muted-foreground">
        Trace técnico sem conteúdo de mensagens, credenciais ou dados pessoais.
      </p>
    </div>
  );
}

export default function EvaLiveMapV11Page() {
  const runtime = useEvaV11Runtime();
  const [mode, setMode] = useState<LiveMapMode>("LIVE");
  const [view, setView] = useState<MapView>("2D");
  const [selectedTraceId, setSelectedTraceId] = useState<string | null>(null);
  const allowed =
    hasEvaV11Capability(runtime.data, "executive.read") &&
    hasEvaV11Flag(runtime.data, "eva.live_map") &&
    hasEvaV11Flag(runtime.data, "eva.telemetry.tracing");
  const liveMap = useEvaLiveMap(runtime.data?.empresaId, allowed);
  const snapshot = liveMap.snapshot;
  const selectedTrace = useMemo(
    () =>
      snapshot.traces.find((trace) => trace.id === selectedTraceId) ?? snapshot.traces[0] ?? null,
    [selectedTraceId, snapshot.traces],
  );
  const traceDetail = useEvaLiveMapTrace(selectedTrace?.id ?? null);
  const modeComponents =
    mode === "Problemas"
      ? snapshot.components.filter((item) => item.health === "error" || item.health === "degraded")
      : mode === "Comercial"
        ? snapshot.components.filter(
            (item) =>
              isCommercialNode(item.componentKey) ||
              item.componentKey === "finance.customers" ||
              item.componentKey === "finance.contracts",
          )
        : mode === "Financeiro"
          ? snapshot.components.filter(
              (item) =>
                isFinancialNode(item.componentKey) ||
                item.componentKey === "customer.lifecycle" ||
                item.componentKey === "erp.crm.outbox",
            )
          : mode === "Inteligência"
            ? snapshot.components.filter(
                (item) =>
                  item.layer === "context" || item.layer === "reasoning" || item.kind === "data",
              )
            : mode === "Tecnologia"
              ? snapshot.components.filter(
                  (item) => item.layer === "infrastructure" || item.kind === "infrastructure",
                )
              : snapshot.components;
  // EVA remains the fixed centre of every constellation; filters remove all
  // non-domain satellites and their edges, but never the operating core.
  const visibleComponents =
    mode === "LIVE"
      ? modeComponents
      : snapshot.components.filter(
          (item) =>
            item.componentKey === "eva.core" ||
            modeComponents.some((component) => component.id === item.id),
        );
  const visibleConnections = snapshot.connections.filter(
    (connection) =>
      visibleComponents.some((component) => component.id === connection.sourceId) &&
      visibleComponents.some((component) => component.id === connection.targetId),
  );
  const queues =
    snapshot.queues.length > 0
      ? snapshot.queues
      : snapshot.components
          .filter((component) => component.kind === "queue")
          .map((component) => ({
            id: component.id,
            name: component.name,
            pending: 0,
            processing: 0,
            failed: 0,
            health: component.health,
          }));

  if (runtime.isLoading)
    return (
      <div className="py-12 text-sm text-muted-foreground">Carregando autorização do mapa…</div>
    );
  if (!allowed)
    return (
      <div className="space-y-6 pb-10">
        <PageHeader
          eyebrow="EVA · Observabilidade"
          title="Live Map"
          description="O mapa ao vivo da operação ainda não está liberado para esta empresa. Quando for, ele mostra aqui, em tempo real, por onde passam as conversas, as filas e os agentes."
        />
        <GlassCard className="p-6">
          <p className="text-sm text-muted-foreground">
            Sem essa liberação, nenhum dado da operação é consultado. Se você precisa do mapa, peça
            à equipe de tecnologia que o ative para esta empresa.
          </p>
        </GlassCard>
      </div>
    );

  return (
    <div className="space-y-6 pb-10">
      <PageHeader
        eyebrow="EVA · Observabilidade operacional"
        title="Live Map / Digital Twin"
        description="Topologia e traces em shadow mode: a leitura não altera mensagens, filas, IA, pagamentos ou provedores."
        meta={[
          { label: "modo", value: snapshot.shadow ? "SHADOW" : "LEITURA", tone: "info" },
          { label: "atualizado", value: formatDate(snapshot.generatedAt), tone: "neutral" },
        ]}
        actions={
          <Button
            variant="outline"
            onClick={() => void liveMap.refetch()}
            disabled={liveMap.isFetching}
          >
            <RefreshCw className={cn("mr-2 size-4", liveMap.isFetching && "animate-spin")} />
            Atualizar
          </Button>
        }
      />
      <div className="flex flex-wrap gap-2">
        {MODES.map((item) => (
          <Button
            key={item}
            size="sm"
            variant={mode === item ? "default" : "outline"}
            onClick={() => setMode(item)}
          >
            {item}
          </Button>
        ))}
        <StatusBadge tone="info" icon={<Radio className="size-3.5" />}>
          realtime opcional
        </StatusBadge>
        <span className="flex items-center gap-1.5 self-center text-[10px] uppercase tracking-[.12em] text-cyan-200">
          <span className="size-2 rounded-full bg-cyan-300" />
          comercial
        </span>
        <span className="flex items-center gap-1.5 self-center text-[10px] uppercase tracking-[.12em] text-success">
          <span className="size-2 rounded-full bg-success" />
          financeiro
        </span>
        <div className="ml-auto flex rounded-lg border border-cyan-300/20 bg-foreground/40 p-0.5">
          {(["2D", "3D"] as MapView[]).map((item) => (
            <Button
              key={item}
              size="sm"
              variant={view === item ? "default" : "ghost"}
              className="h-7 px-2 text-[10px]"
              onClick={() => setView(item)}
              aria-pressed={view === item}
              aria-label={`Visualização ${item}`}
            >
              {item === "3D" ? (
                <Boxes className="mr-1 size-3" />
              ) : (
                <Network className="mr-1 size-3" />
              )}
              {item}
            </Button>
          ))}
        </div>
      </div>
      {liveMap.isError ? (
        <GlassCard className="flex items-center gap-3 border-warning/30 p-4 text-sm text-muted-foreground">
          <AlertTriangle className="size-5 text-warning" />A telemetria não respondeu. O fluxo de
          negócio segue independente; tente atualizar quando a leitura estiver disponível.
        </GlassCard>
      ) : null}
      <section className="grid gap-5 xl:grid-cols-[minmax(0,1.2fr)_minmax(22rem,.8fr)]">
        <GlassCard className="p-4 sm:p-6">
          <NeuralMap
            components={mode === "LIVE" ? snapshot.components : visibleComponents}
            connections={mode === "LIVE" ? snapshot.connections : visibleConnections}
            focusedComponentIds={new Set(visibleComponents.map((component) => component.id))}
            mode={mode}
            view={view}
          />
          <div className="mt-4 grid grid-cols-2 gap-2 sm:grid-cols-4">
            <MiniStat label="Componentes" value={visibleComponents.length} icon={ServerCog} />
            <MiniStat label="Conexões" value={visibleConnections.length} icon={Activity} />
            <MiniStat label="Filas" value={queues.length} icon={Workflow} />
            <MiniStat
              label="Erros"
              value={snapshot.errors.length}
              icon={AlertTriangle}
              danger={snapshot.errors.length > 0}
            />
          </div>
          <div className="mt-4 rounded-2xl border border-cyan-300/15 bg-cyan-400/[.035] p-4">
            <div className="mb-3 flex items-center gap-2">
              <GitBranch className="size-4 text-cyan-300" />
              <div>
                <p className="text-sm font-semibold text-cyan-50">
                  Jornada canônica do relacionamento
                </p>
                <p className="text-[11px] text-muted-foreground">
                  Projeção operacional, sem nomes, telefones ou conteúdo de conversa.
                </p>
              </div>
            </div>
            <CommercialLifecycle />
          </div>
          <div className="mt-3 rounded-2xl border border-success/15 bg-success/[.025] p-4">
            <div className="mb-3 flex items-center gap-2">
              <WalletCards className="size-4 text-success" />
              <div>
                <p className="text-sm font-semibold text-success">Funil financeiro canônico</p>
                <p className="text-[11px] text-muted-foreground">
                  Contrato, cobrança e recebimento observados sem valores individuais nem dados
                  pessoais.
                </p>
              </div>
            </div>
            <FinancialLifecycle />
          </div>
        </GlassCard>
        <GlassCard className="p-5">
          <div className="flex items-center justify-between gap-2">
            <div>
              <p className="text-sm font-semibold">Trace inspector</p>
              <p className="text-xs text-muted-foreground">Propagação técnica ponta a ponta</p>
            </div>
            <CircleDot className="size-5 text-primary" />
          </div>
          <div className="mt-4 max-h-32 space-y-2 overflow-auto">
            {snapshot.traces.map((trace) => (
              <button
                key={trace.id}
                onClick={() => setSelectedTraceId(trace.id)}
                className={cn(
                  "flex w-full items-center gap-2 rounded-lg border px-2.5 py-2 text-left text-xs",
                  selectedTrace?.id === trace.id
                    ? "border-primary/50 bg-primary/10"
                    : "border-border/70",
                )}
              >
                <span
                  className={cn(
                    "size-2 rounded-full",
                    trace.status === "error"
                      ? "bg-destructive"
                      : trace.status === "ok"
                        ? "bg-success"
                        : "bg-info",
                  )}
                />
                <span className="min-w-0 flex-1 truncate font-mono">{trace.id}</span>
                <span>{formatLatency(trace.durationMs)}</span>
              </button>
            ))}
          </div>
          <div className="mt-4 border-t border-border/70 pt-4">
            <TraceInspector trace={traceDetail.data ?? selectedTrace} />
          </div>
        </GlassCard>
      </section>
      <GlassCard className="p-5">
        <div className="flex items-center gap-2">
          <ServerCog className="size-5 text-primary" />
          <div>
            <h2 className="font-semibold">Infraestrutura que sustenta a malha</h2>
            <p className="text-xs text-muted-foreground">
              Dois nós de servidor, visíveis sem expor endereços, credenciais ou payloads.
            </p>
          </div>
        </div>
        <div className="mt-4">
          <InfrastructureRack components={snapshot.components} />
        </div>
      </GlassCard>
      <section className="grid gap-5 lg:grid-cols-2">
        <GlassCard className="p-5">
          <div className="flex items-center gap-2">
            <Workflow className="size-5 text-primary" />
            <h2 className="font-semibold">Filas e throughput</h2>
          </div>
          <div className="mt-4 space-y-3">
            {queues.length ? (
              queues.map((queue) => (
                <div key={queue.id} className="rounded-xl border border-border/70 p-3">
                  <div className="flex items-center justify-between gap-3">
                    <span className="text-sm font-medium">{queue.name}</span>
                    <StatusBadge tone={healthTone(queue.health)}>{queue.health}</StatusBadge>
                  </div>
                  <p className="mt-2 text-xs text-muted-foreground">
                    {snapshot.queues.length
                      ? `pendentes ${queue.pending} · processando ${queue.processing} · falhas ${queue.failed}`
                      : "Contadores ainda indisponíveis no read model seguro."}
                  </p>
                </div>
              ))
            ) : (
              <p className="text-sm text-muted-foreground">
                Sem filas expostas no snapshot seguro.
              </p>
            )}
          </div>
        </GlassCard>
        <GlassCard className="p-5">
          <div className="flex items-center gap-2">
            <ServerCog className="size-5 text-primary" />
            <h2 className="font-semibold">Componentes e infraestrutura</h2>
          </div>
          <div className="mt-4 space-y-2">
            {visibleComponents.length ? (
              visibleComponents.map((component) => (
                <div
                  key={component.id}
                  className="flex items-center gap-3 rounded-xl border border-border/70 px-3 py-2.5"
                >
                  <span className={cn("size-2.5 rounded-full", healthDot(component.health))} />
                  <div className="min-w-0 flex-1">
                    <p className="truncate text-sm font-medium">{component.name}</p>
                    <p className="truncate text-xs text-muted-foreground">
                      {component.layer} · visto {formatDate(component.lastSeenAt)}
                    </p>
                  </div>
                  <span className="text-xs text-muted-foreground">
                    {formatLatency(component.latencyMs)}
                  </span>
                </div>
              ))
            ) : (
              <p className="text-sm text-muted-foreground">
                {mode === "Problemas"
                  ? "Nenhum componente degradado no snapshot."
                  : "Aguardando telemetria segura."}
              </p>
            )}
          </div>
        </GlassCard>
      </section>
      <p className="flex items-center gap-2 text-xs text-muted-foreground">
        <Clock3 className="size-3.5" />O Live Map é fail-open para a operação e fail-closed para a
        visualização: falhas de leitura nunca bloqueiam o fluxo real.
      </p>
    </div>
  );
}

function MiniStat({
  label,
  value,
  icon: Icon,
  danger = false,
}: {
  label: string;
  value: number;
  icon: typeof Activity;
  danger?: boolean;
}) {
  return (
    <div className="rounded-xl border border-border/70 bg-background/30 p-3">
      <Icon className={cn("size-4", danger ? "text-destructive" : "text-primary")} />
      <p className="mt-2 text-lg font-semibold">{value}</p>
      <p className="text-[10px] uppercase tracking-[.12em] text-muted-foreground">{label}</p>
    </div>
  );
}
