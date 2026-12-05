import { useQuery } from "@tanstack/react-query";
import { AlertTriangle, Clock, TrendingUp } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Skeleton } from "@/components/ui/skeleton";
import { EmptyState, MetricCard } from "@/components/eva";
import { cn } from "@/lib/utils";
import {
  fetchFunnelPanel,
  findBottlenecks,
  phaseInfo,
  stageConversion,
} from "@/lib/eva/funnel-phases";

const brl = new Intl.NumberFormat("pt-BR", { style: "currency", currency: "BRL" });
const percent = new Intl.NumberFormat("pt-BR", { style: "percent", maximumFractionDigits: 0 });

function formatStalled(hours: number | null) {
  if (hours === null) return "—";
  if (hours < 24) return `${Math.round(hours)} h`;
  return `${Math.round(hours / 24)} d`;
}

/** Painel do funil na Diretoria: conversão por etapa, tempo parado, gargalos e previsão de receita. */
export function FunnelPanelView({ empresaId }: { empresaId: string | undefined }) {
  const query = useQuery({
    queryKey: ["crm-funnel-panel", empresaId],
    enabled: Boolean(empresaId),
    staleTime: 60_000,
    retry: false,
    queryFn: () => fetchFunnelPanel(empresaId as string),
  });

  if (query.isLoading) {
    return (
      <div className="space-y-3" role="status" aria-label="Carregando painel do funil">
        <Skeleton className="h-24 w-full" />
        <Skeleton className="h-56 w-full" />
      </div>
    );
  }
  if (query.isError) {
    return (
      <div className="rounded-lg border border-dashed p-6 text-center">
        <p className="font-semibold">Não foi possível carregar o painel do funil</p>
        <p className="mt-1 text-sm text-muted-foreground">
          Seus leads não foram alterados. Tente de novo em instantes.
        </p>
        <Button className="mt-4" onClick={() => void query.refetch()}>
          Tentar novamente
        </Button>
      </div>
    );
  }
  const panel = query.data;
  if (!panel || panel.stages.length === 0) {
    return (
      <EmptyState
        icon={TrendingUp}
        title="Ainda sem dados do funil"
        description="Quando os leads começarem a andar pelas etapas, a conversão e o tempo parado aparecem aqui."
      />
    );
  }
  const bottlenecks = findBottlenecks(panel.stages);
  const totalOverdue = panel.stages.reduce((sum, stage) => sum + stage.overdueLeads, 0);
  return (
    <div className="space-y-4" data-testid="crm-painel-funil">
      <div className="grid gap-3 sm:grid-cols-3">
        <MetricCard
          label="Previsão de receita"
          value={brl.format(panel.revenueForecastCents / 100)}
          helper="Chance de fechar × valor de cada etapa"
          icon={TrendingUp}
          tone="success"
        />
        <MetricCard
          label="Parados além do prazo"
          value={totalOverdue}
          helper="Somando todas as etapas"
          icon={Clock}
          tone={totalOverdue > 0 ? "warning" : "neutral"}
        />
        <MetricCard
          label="Gargalos"
          value={bottlenecks.length}
          helper={bottlenecks[0] ? `Maior: ${bottlenecks[0].name}` : "Nenhum por enquanto"}
          icon={AlertTriangle}
          tone={bottlenecks.length > 0 ? "danger" : "neutral"}
        />
      </div>

      <div className="overflow-x-auto rounded-lg border">
        <table className="w-full min-w-[560px] text-sm">
          <thead className="bg-muted/50 text-left text-xs text-muted-foreground">
            <tr>
              <th className="px-3 py-2 font-medium">Etapa</th>
              <th className="px-3 py-2 text-right font-medium">Contatos</th>
              <th className="px-3 py-2 text-right font-medium">Conversão</th>
              <th className="px-3 py-2 text-right font-medium">Tempo parado</th>
              <th className="px-3 py-2 text-right font-medium">Além do prazo</th>
            </tr>
          </thead>
          <tbody>
            {panel.stages.map((stage) => {
              const conversion = stageConversion(stage);
              const bottleneck = bottlenecks.some((item) => item.stageId === stage.stageId);
              return (
                <tr
                  key={stage.stageId}
                  data-testid="painel-funil-linha"
                  data-gargalo={bottleneck ? "sim" : "nao"}
                  className={cn("border-t", bottleneck && "bg-destructive/5")}
                >
                  <td className="px-3 py-2">
                    <span className="flex items-center gap-2">
                      {stage.phase ? (
                        <span
                          className={cn("h-2 w-2 rounded-full", phaseInfo(stage.phase).dot)}
                          aria-hidden="true"
                        />
                      ) : null}
                      <span className="font-medium">{stage.name}</span>
                      {bottleneck ? (
                        <span className="rounded-full border eva-tone-danger px-2 py-0.5 text-[11px]">
                          Gargalo
                        </span>
                      ) : null}
                    </span>
                  </td>
                  <td className="px-3 py-2 text-right tabular-nums">{stage.leads}</td>
                  <td className="px-3 py-2 text-right tabular-nums">
                    {conversion === null ? "—" : percent.format(conversion)}
                  </td>
                  <td className="px-3 py-2 text-right tabular-nums">
                    {formatStalled(stage.avgStalledHours)}
                  </td>
                  <td className="px-3 py-2 text-right tabular-nums">{stage.overdueLeads}</td>
                </tr>
              );
            })}
          </tbody>
        </table>
      </div>
    </div>
  );
}
