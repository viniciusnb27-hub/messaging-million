import { Bot, ExternalLink, ListChecks, RefreshCw, ShieldCheck } from "lucide-react";
import { Link } from "react-router-dom";
import { OwnerOnlyNotice } from "@/components/eva/OwnerOnlyNotice";
import { GlassCard, PageHeader, StatusBadge } from "@/components/eva";
import { V11ReadModelError, V11ReadModelLoading } from "@/components/eva/V11ReadModelState";
import { Button } from "@/components/ui/button";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { useEvaOrchestraReadiness } from "@/lib/eva/v11/api";
import { hasEvaV11Capability, hasEvaV11Flag } from "@/lib/eva/v11/runtime";

function PostureItem({ label, value }: { label: string; value: string }) {
  return (
    <div className="rounded-2xl border border-border/60 bg-background/30 p-4">
      <p className="text-xs font-semibold uppercase tracking-[0.16em] text-muted-foreground">
        {label}
      </p>
      <p className="mt-2 font-medium text-foreground">{value}</p>
    </div>
  );
}

export default function OrchestraV11Page() {
  const runtime = useEvaV11Runtime();
  const context = runtime.data;
  const allowed =
    Boolean(context) &&
    context?.ownerCLevel === true &&
    hasEvaV11Capability(context, "orchestration.read") &&
    hasEvaV11Flag(context, "eva.orchestration_center");
  const summary = useEvaOrchestraReadiness(allowed ? context?.empresaId : null);

  if (runtime.isLoading) return <V11ReadModelLoading />;
  if (!allowed) return <OwnerOnlyNotice />;
  if (summary.isLoading) return <V11ReadModelLoading />;
  if (summary.isError || !summary.data) {
    return (
      <V11ReadModelError
        message="A postura da Orquestra não pôde ser lida. Nenhuma execução automática foi liberada."
        onRetry={() => void summary.refetch()}
      />
    );
  }

  const orchestra = summary.data.orchestra;
  return (
    <div className="space-y-6 pb-8">
      <PageHeader
        eyebrow="Agentes e Automação"
        title="Orquestra EVA"
        description="Visão segura da futura coordenação multiagente. Agentes propõem; políticas, capabilities e aprovação humana continuam decidindo."
        meta={[
          { label: "Modo", value: "Planejado — sem execução", tone: "warning" },
          { label: "Execução", value: "Sem automação", tone: "success" },
        ]}
        actions={
          <Button
            variant="outline"
            onClick={() => void summary.refetch()}
            disabled={summary.isFetching}
          >
            <RefreshCw className={summary.isFetching ? "animate-spin" : undefined} />
            Atualizar status
          </Button>
        }
      />

      <GlassCard className="p-6">
        <div className="flex flex-wrap items-start justify-between gap-4">
          <div className="flex items-start gap-3">
            <div className="grid size-12 place-items-center rounded-2xl border border-primary/20 bg-primary/10 text-primary">
              <Bot className="size-6" aria-hidden="true" />
            </div>
            <div>
              <h2 className="text-xl font-semibold">Situação da decisão</h2>
              <p className="mt-1 max-w-2xl text-sm leading-6 text-muted-foreground">
                O control plane MCP autenticado está preparado para leituras governadas. A Orquestra
                continua sem execução externa: esta tela não cria agentes, agenda rotinas, envia
                mensagens ou altera prompts.
              </p>
            </div>
          </div>
          <StatusBadge tone="warning">Planejado — sem execução</StatusBadge>
        </div>

        <div className="mt-6 grid gap-3 sm:grid-cols-2 xl:grid-cols-3">
          <PostureItem label="Estado" value={orchestra.mode.replaceAll("_", " ")} />
          <PostureItem label="Aprovação" value="Não aprovada" />
          <PostureItem label="Ferramentas externas" value="Bloqueadas" />
          <PostureItem label="Rede" value="Bloqueada" />
          <PostureItem label="MCP control plane" value="Preparado — leitura autenticada" />
          <PostureItem
            label="Última decisão"
            value={
              orchestra.lastDecisionAt
                ? new Date(orchestra.lastDecisionAt).toLocaleString("pt-BR")
                : "Nenhuma registrada"
            }
          />
        </div>
      </GlassCard>

      <section className="grid gap-5 lg:grid-cols-2">
        <GlassCard className="p-6">
          <div className="flex items-center gap-3">
            <ListChecks className="size-5 text-primary" aria-hidden="true" />
            <h2 className="font-semibold">Próximo contrato seguro</h2>
          </div>
          <ol className="mt-4 space-y-3 text-sm leading-6 text-muted-foreground">
            <li>1. Registro de capabilities permitidas por empresa.</li>
            <li>2. Decisão redigida em modo shadow, sem executar ferramentas.</li>
            <li>3. Maker-checker e aprovação humana antes de qualquer comando.</li>
            <li>4. Ledger idempotente, auditoria e kill switch.</li>
          </ol>
        </GlassCard>

        <GlassCard className="p-6">
          <div className="flex items-center gap-3">
            <ShieldCheck className="size-5 text-primary" aria-hidden="true" />
            <h2 className="font-semibold">Ações disponíveis agora</h2>
          </div>
          <p className="mt-3 text-sm leading-6 text-muted-foreground">
            Apenas navegação interna para conferir agentes individuais e logs existentes. Nenhuma
            ação de Orquestra é executável nesta versão.
          </p>
          <div className="mt-5 flex flex-wrap gap-2">
            <Button asChild variant="outline">
              <Link to="/fluxos?aba=agentes">Ver agentes</Link>
            </Button>
            <Button asChild variant="outline">
              <Link to="/inbox?aba=historico">
                Ver logs <ExternalLink className="size-4" />
              </Link>
            </Button>
          </div>
        </GlassCard>
      </section>
    </div>
  );
}
