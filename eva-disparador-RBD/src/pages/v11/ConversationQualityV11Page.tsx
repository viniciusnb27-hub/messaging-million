import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { Check, MessageSquareWarning, ScanSearch, Star, X } from "lucide-react";
import { GlassCard, MetricCard, PageHeader, StatusBadge } from "@/components/eva";
import { EmptyDataState, ErrorDataState, LoadingState } from "@/components/eva/ds";
import { Button } from "@/components/ui/button";
import { toast } from "sonner";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import {
  decideSuggestion,
  fetchConversationQuality,
  type LowScoreConversation,
} from "@/lib/eva/conversation-quality";
import { formatDateBR } from "@/lib/eva/v11/format";

const PERIOD_DAYS = 30;

function LowScoreItem({ item }: { item: LowScoreConversation }) {
  const details = [
    item.mainObjection ? `Objeção: ${item.mainObjection}` : null,
    item.lossReason ? `Motivo da perda: ${item.lossReason}` : null,
    item.stuckStage ? `Travou em: ${item.stuckStage}` : null,
  ].filter(Boolean);
  return (
    <li className="space-y-1 rounded-lg border p-3 text-sm">
      <div className="flex flex-wrap items-center gap-2">
        <StatusBadge tone="danger">Nota {item.qualityScore ?? "—"} de 5</StatusBadge>
        <StatusBadge tone={item.outcome === "won" ? "success" : "warning"}>
          {item.outcome === "won" ? "Venda fechada" : "Venda perdida"}
        </StatusBadge>
        <span className="text-xs text-muted-foreground">{formatDateBR(item.createdAt)}</span>
      </div>
      {item.summary ? <p>{item.summary}</p> : null}
      <p className="text-xs text-muted-foreground">
        {details.length ? details.join(" · ") : "Sem detalhes registrados."}
      </p>
    </li>
  );
}

/** Revisão semanal da qualidade das conversas de venda da Eva (leitura + decisão das sugestões). */
export default function ConversationQualityV11Page() {
  const runtime = useEvaV11Runtime();
  const empresaId = runtime.data?.empresaId ?? null;
  const queryClient = useQueryClient();
  const queryKey = ["eva-conversation-quality", empresaId];

  const quality = useQuery({
    queryKey,
    enabled: Boolean(empresaId),
    queryFn: () => fetchConversationQuality(empresaId as string, PERIOD_DAYS),
  });

  const decide = useMutation({
    mutationFn: (input: { id: string; decision: "approved" | "rejected" }) =>
      decideSuggestion(input.id, input.decision),
    onSuccess: (done, input) => {
      toast.success(
        !done
          ? "Esta sugestão já foi decidida"
          : input.decision === "approved"
            ? "Sugestão aprovada"
            : "Sugestão recusada",
      );
      void queryClient.invalidateQueries({ queryKey });
    },
    onError: () =>
      toast.error("Não foi possível salvar a decisão", {
        description: "Só a Diretoria pode aprovar ou recusar. Tente novamente.",
      }),
  });

  if (runtime.isLoading || (empresaId && quality.isLoading)) return <LoadingState />;
  if (!empresaId) {
    return (
      <EmptyDataState
        title="Nenhuma empresa selecionada"
        description="Escolha uma empresa para ver a qualidade das conversas."
      />
    );
  }
  if (quality.isError) {
    return <ErrorDataState onRetry={() => void quality.refetch()} />;
  }

  const view = quality.data;
  const analyzed = view?.analyzed ?? 0;
  const lowScore = view?.lowScore ?? [];
  const suggestions = view?.suggestions ?? [];

  return (
    <div className="space-y-6 pb-8">
      <PageHeader
        title="Qualidade das conversas"
        description={`Nota da Eva nas conversas de venda dos últimos ${PERIOD_DAYS} dias, o que travou a venda e o que ajustar. Só você decide o que mudar.`}
      />

      <div className="grid gap-4 sm:grid-cols-3">
        <MetricCard
          label="Nota média"
          value={view?.avgScore != null ? `${String(view.avgScore).replace(".", ",")} de 5` : "—"}
          helper={analyzed ? "Média das conversas analisadas" : "Ainda sem análise"}
          icon={Star}
        />
        <MetricCard
          label="Conversas analisadas"
          value={analyzed}
          helper={
            view?.lastRunAt
              ? `Última análise em ${formatDateBR(view.lastRunAt)}`
              : "Nenhuma análise feita ainda"
          }
          icon={ScanSearch}
        />
        <MetricCard
          label="Objeção mais comum"
          value={view?.topObjection ?? "—"}
          helper={view?.topObjection ? `${view.topObjectionCount} conversas` : "Sem objeções"}
          icon={MessageSquareWarning}
        />
      </div>

      <GlassCard className="space-y-3 p-4 sm:p-6">
        <h2 className="text-lg font-semibold">Conversas com nota baixa</h2>
        {lowScore.length === 0 ? (
          <EmptyDataState
            title="Nenhuma conversa com nota baixa"
            description="Quando a análise semanal rodar, as conversas com nota 1 ou 2 aparecem aqui."
          />
        ) : (
          <ul className="space-y-2">
            {lowScore.map((item) => (
              <LowScoreItem key={item.id} item={item} />
            ))}
          </ul>
        )}
      </GlassCard>

      <GlassCard className="space-y-3 p-4 sm:p-6">
        <h2 className="text-lg font-semibold">Sugestões esperando sua decisão</h2>
        {suggestions.length === 0 ? (
          <EmptyDataState
            title="Nenhuma sugestão pendente"
            description="As sugestões de ajuste nos textos da Eva aparecem aqui depois da próxima análise."
          />
        ) : (
          <ul className="space-y-2">
            {suggestions.map((item) => (
              <li key={item.id} className="space-y-2 rounded-lg border p-3 text-sm">
                <div className="flex flex-wrap items-center gap-2">
                  <StatusBadge tone="info">
                    {item.kind === "prompt" ? "Instrução da Eva" : "Modelo de mensagem"}
                  </StatusBadge>
                  <span className="font-medium">{item.title}</span>
                </div>
                <p className="text-muted-foreground">{item.suggestion}</p>
                <div className="flex flex-wrap gap-2">
                  <Button
                    size="sm"
                    className="min-h-11"
                    disabled={decide.isPending}
                    onClick={() => decide.mutate({ id: item.id, decision: "approved" })}
                  >
                    <Check className="mr-1 h-4 w-4" aria-hidden="true" />
                    Aprovar
                  </Button>
                  <Button
                    size="sm"
                    variant="outline"
                    className="min-h-11"
                    disabled={decide.isPending}
                    onClick={() => decide.mutate({ id: item.id, decision: "rejected" })}
                  >
                    <X className="mr-1 h-4 w-4" aria-hidden="true" />
                    Recusar
                  </Button>
                </div>
              </li>
            ))}
          </ul>
        )}
      </GlassCard>
    </div>
  );
}
