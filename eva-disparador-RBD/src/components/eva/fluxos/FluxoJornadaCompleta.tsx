import { ArrowDown, PencilRuler } from "lucide-react";
import { Button } from "@/components/ui/button";
import { GlassCard, StatusBadge } from "@/components/eva/primitives";
import { EmptyDataState, ErrorDataState, LoadingState } from "@/components/eva/ds/States";
import { FluxoCanvas } from "@/components/eva/fluxos/FluxoCanvas";
import { useFluxosDetalhes } from "@/lib/eva/fluxos/hooks";
import { fluxosDaJornada, grafoVigente } from "@/lib/eva/fluxos/jornada";
import { FLUXO_STATUS_LABEL, type FluxoResumo } from "@/lib/eva/fluxos/types";

const SEM_NUMEROS = {};
const NENHUM = new Set<string>();

/**
 * Jornada completa: os Flows de sistema, um embaixo do outro, na ordem em que o cliente passa
 * (entrada, venda, cobrança, pós-venda). Só leitura: para mudar um passo, abre o Flow dele.
 */
export function FluxoJornadaCompleta({
  lista,
  tema,
  onAbrirFluxo,
}: {
  lista: FluxoResumo[];
  tema: "claro" | "escuro";
  onAbrirFluxo: (flowId: string) => void;
}) {
  const etapas = fluxosDaJornada(lista);
  const detalhes = useFluxosDetalhes(etapas.map((f) => f.id));

  if (etapas.length === 0) {
    return (
      <EmptyDataState
        title="Nenhum Flow de sistema"
        description="A jornada completa junta os Flows de sistema (entrada, venda, cobrança e pós-venda)."
      />
    );
  }

  return (
    <div className="space-y-2" data-testid="fluxo-jornada-completa">
      {etapas.map((flow, i) => {
        const consulta = detalhes[i];
        const graph = grafoVigente(consulta?.data);
        return (
          <div key={flow.id} className="space-y-2" data-testid="fluxo-jornada-etapa">
            {i > 0 ? (
              <div className="flex justify-center text-muted-foreground" aria-hidden>
                <ArrowDown className="size-5" />
              </div>
            ) : null}
            <GlassCard className="overflow-hidden">
              <header className="flex flex-wrap items-center justify-between gap-2 border-b border-border/50 p-4">
                <div className="flex flex-wrap items-center gap-2">
                  <h3 className="text-sm font-semibold text-foreground">
                    {i + 1}. {flow.name}
                  </h3>
                  <StatusBadge tone={flow.status === "PUBLICADO" ? "success" : "neutral"}>
                    {FLUXO_STATUS_LABEL[flow.status]}
                  </StatusBadge>
                  {graph ? (
                    <span className="text-xs text-muted-foreground">
                      {graph.nodes.length} passos
                    </span>
                  ) : null}
                </div>
                <Button variant="outline" size="sm" onClick={() => onAbrirFluxo(flow.id)}>
                  <PencilRuler className="size-4" /> Abrir este Flow
                </Button>
              </header>
              {consulta?.isLoading ? (
                <div className="p-5">
                  <LoadingState rows={2} />
                </div>
              ) : consulta?.isError || !graph ? (
                <div className="p-5">
                  <ErrorDataState onRetry={() => void consulta?.refetch()} />
                </div>
              ) : (
                <div className="h-[26rem]">
                  <FluxoCanvas
                    flowKey={`jornada:${flow.id}`}
                    graph={graph}
                    contagens={null}
                    problemasPorNo={SEM_NUMEROS}
                    errosPorNo={SEM_NUMEROS}
                    calorPorNo={SEM_NUMEROS}
                    destacados={NENHUM}
                    noAtivo={null}
                    tema={tema}
                    readOnly
                    selectedNodeId={null}
                    onSelectNode={() => undefined}
                    onGraphChange={() => undefined}
                  />
                </div>
              )}
            </GlassCard>
          </div>
        );
      })}
    </div>
  );
}
