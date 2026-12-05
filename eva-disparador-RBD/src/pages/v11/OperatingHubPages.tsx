import { OperatingWorkspacePage } from "@/components/eva/OperatingWorkspacePage";
import { PreservedToolsPanel } from "@/components/eva";
import { NextBestActionPanel } from "@/components/eva/crm-intelligence/NextBestActionPanel";
import { useEvaNextBestActions } from "@/hooks/useEvaCrmIntelligence";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { GlassCard, StatusBadge } from "@/components/eva";

export function OperationsControlTowerV11Page() {
  const runtime = useEvaV11Runtime();
  const nextBestActions = useEvaNextBestActions(runtime.data?.empresaId);

  return (
    <div className="space-y-6 pb-10">
      <GlassCard className="space-y-3 p-5 sm:p-6">
        <div className="flex flex-wrap items-start justify-between gap-3">
          <div>
            <p className="text-xs font-semibold uppercase tracking-[0.24em] text-primary/80">
              Supervisão
            </p>
            <h1 className="mt-2 text-2xl font-semibold">Central de Supervisão</h1>
            <p className="mt-1 max-w-3xl text-sm leading-6 text-muted-foreground">
              Exceções, handoffs e capacidade antes de resultados agregados. As recomendações são
              somente propostas: aprovações e redistribuições continuam nas autoridades existentes.
            </p>
          </div>
          <StatusBadge tone="info">Contexto operacional ativo</StatusBadge>
        </div>
        <div className="grid gap-2 text-sm text-muted-foreground sm:grid-cols-3">
          <p>Priorize SLA, riscos e handoffs antes de métricas.</p>
          <p>Abra o contexto de trabalho para capacidade e responsáveis.</p>
          <p>Resultados e comissão permanecem nas rotas já autorizadas.</p>
        </div>
      </GlassCard>
      {/* Decisão do dono de 26/10 (item 14, Éden como Manual): sem o painel "Control Tower" em
          modo shadow; ficam os números e as propostas. */}
      <NextBestActionPanel data={nextBestActions.data} />
      <OperatingWorkspacePage
        config={{
          workspace: "operations.control-tower",
          title: "Exceções e capacidade da equipe",
          description: "Filas, handoffs e decisões de capacidade no contexto autorizado.",
          createCommandType: "operations.control-note.upsert",
          aggregateType: "operations.control-note",
          createLabel: "Registrar ocorrência",
          supportsDueDate: true,
        }}
      />
      <PreservedToolsPanel hub="operations" />
    </div>
  );
}

export function AcademyInternalWorkspaceV11Page() {
  return (
    <OperatingWorkspacePage
      config={{
        workspace: "people.academy",
        title: "Academy",
        description:
          "Treinamento interno da EVA ligado a pessoas, produto, capability e certificação. O fluxo normal não redireciona para um segundo login.",
        createCommandType: "academy.progress-note.upsert",
        aggregateType: "academy.progress",
        createLabel: "Registrar progresso",
        supportsDueDate: true,
      }}
    />
  );
}

export function GovernanceWorkspaceV11Page() {
  return (
    <div className="space-y-6 pb-10">
      <OperatingWorkspacePage
        config={{
          workspace: "governance.policy",
          title: "Governança",
          description:
            "Políticas, decisões e conflitos sob a precedência Safety > Privacy > Security > Legal > Business > Product > UX > Cost.",
          createCommandType: "governance.policy-note.upsert",
          aggregateType: "governance.policy-note",
          createLabel: "Registrar decisão",
        }}
      />
      <PreservedToolsPanel hub="governance" />
    </div>
  );
}
