import { Navigate } from "react-router-dom";
import { PageHeader } from "@/components/eva";
import { NextActionCard } from "@/components/eva/unified/NextActionCard";
import { ReadinessStateCard } from "@/components/eva/unified/ReadinessStateCard";
import { SourceFreshnessBadge } from "@/components/eva/unified/SourceFreshnessBadge";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { getEvaV11Module } from "@/lib/eva/v11/modules";
import { hasEvaV11Capability, hasEvaV11Flag } from "@/lib/eva/v11/runtime";
import { V11ReadModelLoading } from "@/components/eva/V11ReadModelState";

export function V11ModuleScaffold({ moduleKey }: { moduleKey: string }) {
  const module = getEvaV11Module(moduleKey);
  const runtime = useEvaV11Runtime();

  if (!module) return null;
  if (runtime.isLoading) return <V11ReadModelLoading />;

  const context = runtime.data;
  if (
    !context ||
    !hasEvaV11Flag(context, module.flag) ||
    !hasEvaV11Capability(context, module.capability)
  ) {
    return <Navigate to="/dashboard" replace />;
  }

  return (
    <div className="space-y-6 pb-8">
      <PageHeader
        eyebrow={module.group}
        title={module.title}
        description="Workspace governado por capability e feature flag, com estado de readiness e próximo passo explícitos."
      />
      <div className="grid gap-4 md:grid-cols-3">
        <ReadinessStateCard
          title="Readiness"
          description="Código, flag e capability"
          state="ready"
          detail="Rota protegida e disponível para validação humana."
        />
        <ReadinessStateCard
          title="Fonte"
          description="Runtime EVA"
          state="partial"
          detail="Read model específico do domínio deve ser validado nesta lane."
        />
        <ReadinessStateCard
          title="Efeito"
          description="Mutação sensível"
          state="blocked"
          detail="Somente leitura"
        />
      </div>
      <div className="grid gap-4 md:grid-cols-2">
        <NextActionCard
          title="Próxima ação controlada"
          description="Validar o fluxo principal deste domínio com dados de homologação e registrar a evidência no mesmo SHA."
          action={
            <button type="button" disabled className="rounded-md border px-3 py-2 text-sm">
              Aguardando gate humano
            </button>
          }
        />
        <ReadinessStateCard
          title="Freshness"
          description="Atualização da projeção"
          state="partial"
          detail={<SourceFreshnessBadge freshness="unknown" />}
        />
      </div>
    </div>
  );
}
