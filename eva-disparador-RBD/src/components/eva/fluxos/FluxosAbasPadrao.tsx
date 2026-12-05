import { Link } from "react-router-dom";
import { ArrowUpRight, Bot, ShieldCheck } from "lucide-react";
import { Button } from "@/components/ui/button";
import { GlassCard, StatusBadge } from "@/components/eva/primitives";
import { EmptyDataState, ErrorDataState, LoadingState } from "@/components/eva/ds/States";
import { useFluxoExecucoes } from "@/lib/eva/fluxos/hooks";
import { FLUXO_EXECUCAO_LABEL, type FluxoExecucaoStatus } from "@/lib/eva/fluxos/types";
import type { FluxosAgentesTabProps, FluxosExecucoesTabProps } from "./slots";

/**
 * Conteúdo padrão da aba Agentes enquanto a W3 não registra o componente dela
 * (`registerFluxosAgentesTab`). Aponta para a tela real de agentes e reserva o lugar do Supervisor.
 */
export function FluxosAgentesPadrao(_props: FluxosAgentesTabProps) {
  return (
    <div data-testid="aba-agentes-padrao" className="grid gap-4 md:grid-cols-2 xl:grid-cols-3">
      <Link to="/agents" className="group block h-full">
        <GlassCard className="flex h-full min-h-36 flex-col p-5 transition group-hover:border-primary/40 group-hover:bg-primary/[0.03]">
          <div className="flex items-start justify-between gap-3">
            <span className="flex size-10 items-center justify-center rounded-xl bg-primary/15 text-primary">
              <Bot className="size-5" aria-hidden />
            </span>
            <ArrowUpRight className="size-4 shrink-0 text-muted-foreground transition group-hover:text-primary" />
          </div>
          <h3 className="mt-3 text-base font-semibold">Agentes de venda e atendimento</h3>
          <p className="mt-1 flex-1 text-sm leading-6 text-muted-foreground">
            Nome, função, chips e as instruções de cada agente, editáveis à mão.
          </p>
        </GlassCard>
      </Link>
      <GlassCard className="flex h-full min-h-36 flex-col p-5">
        <div className="flex items-start justify-between gap-3">
          <span className="eva-tone-success flex size-10 items-center justify-center rounded-xl">
            <ShieldCheck className="size-5" aria-hidden />
          </span>
          <StatusBadge tone="info">Em preparação</StatusBadge>
        </div>
        <h3 className="mt-3 text-base font-semibold">Supervisor</h3>
        <p className="mt-1 flex-1 text-sm leading-6 text-muted-foreground">
          Confere o Flow de hora em hora: checagens de hoje, problemas abertos e corrigidos.
        </p>
      </GlassCard>
    </div>
  );
}

const TONE: Record<FluxoExecucaoStatus, "info" | "success" | "warning" | "danger"> = {
  EM_ANDAMENTO: "info",
  CONCLUIDA: "success",
  AGUARDANDO_HUMANO: "warning",
  ERRO: "danger",
};

const dataHora = (iso: string) =>
  new Date(iso).toLocaleString("pt-BR", { dateStyle: "short", timeStyle: "short" });

/** Lista padrão da aba Execuções enquanto a W1 não registra a dela (`registerFluxosExecucoesTab`). */
export function FluxosExecucoesPadrao({ empresaId, flowId }: FluxosExecucoesTabProps) {
  const execucoes = useFluxoExecucoes(empresaId, flowId);
  if (execucoes.isLoading) return <LoadingState rows={3} />;
  if (execucoes.isError) return <ErrorDataState onRetry={() => void execucoes.refetch()} />;
  const lista = execucoes.data ?? [];
  if (lista.length === 0) {
    return (
      <EmptyDataState
        title="Nenhuma execução ainda"
        description="Quando um Flow publicado começar a rodar para um lead, ele aparece aqui com o passo atual."
        action={
          <Button asChild variant="outline">
            <Link to="/fluxos?aba=flow">Ver o Flow</Link>
          </Button>
        }
      />
    );
  }
  return (
    <ul data-testid="aba-execucoes-padrao" className="grid gap-3 md:grid-cols-2 xl:grid-cols-3">
      {lista.map((run) => (
        <li key={run.id}>
          <GlassCard className="h-full p-4">
            <div className="flex items-start justify-between gap-2">
              <p className="text-sm font-semibold text-foreground">{run.lead_ref}</p>
              <StatusBadge tone={TONE[run.status]}>{FLUXO_EXECUCAO_LABEL[run.status]}</StatusBadge>
            </div>
            <p className="mt-1 text-xs text-muted-foreground">{run.flow_name}</p>
            <p className="mt-3 text-sm text-foreground">
              Passo atual: <span className="font-medium">{run.current_node_label ?? "–"}</span>
            </p>
            <p className="mt-1 text-xs text-muted-foreground">
              Atualizado {dataHora(run.updated_at)}
            </p>
          </GlassCard>
        </li>
      ))}
    </ul>
  );
}
