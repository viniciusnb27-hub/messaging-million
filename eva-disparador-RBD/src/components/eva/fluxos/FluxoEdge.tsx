import { memo, useState } from "react";
import {
  BaseEdge,
  EdgeLabelRenderer,
  getSmoothStepPath,
  type Edge,
  type EdgeProps,
} from "@xyflow/react";
import { Plus } from "lucide-react";
import { Popover, PopoverContent, PopoverTrigger } from "@/components/ui/popover";
import { FLUXO_NODE_CATALOG, FLUXO_PALETTE_ORDER } from "@/lib/eva/fluxos/node-catalog";
import type { FluxoEdgeCondition, FluxoNodeType } from "@/lib/eva/fluxos/types";

export type FluxoEdgeData = {
  condition?: FluxoEdgeCondition;
  /** "64%" quando há conversão ao vivo. */
  conversao: string | null;
  /** Token de cor do nó de origem (`--fx-agente`). */
  cor: string;
  destacado: boolean;
  readOnly: boolean;
  /** Item 7: insere um passo entre os dois nós desta seta. */
  onInserir?: (edgeId: string, type: FluxoNodeType) => void;
};

export type FluxoFlowEdge = Edge<FluxoEdgeData, "fluxo">;

/** Seta com a cor do nó de origem (verde/âmbar em sim/não), a conversão no meio e o "+" para inserir. */
export const FluxoEdge = memo(function FluxoEdge({
  id,
  sourceX,
  sourceY,
  targetX,
  targetY,
  sourcePosition,
  targetPosition,
  data,
  selected,
  markerEnd,
}: EdgeProps<FluxoFlowEdge>) {
  const [aberto, setAberto] = useState(false);
  const [path, labelX, labelY] = getSmoothStepPath({
    sourceX,
    sourceY,
    targetX,
    targetY,
    sourcePosition,
    targetPosition,
    borderRadius: 18,
  });
  const token =
    data?.condition === "sim"
      ? "--fx-sim"
      : data?.condition === "nao"
        ? "--fx-nao"
        : (data?.cor ?? "--fx-edge");
  const rotulo = [
    data?.condition === "sim" ? "sim" : data?.condition === "nao" ? "não" : null,
    data?.conversao ? `${data.conversao} →` : null,
  ]
    .filter(Boolean)
    .join(" · ");

  return (
    <>
      <BaseEdge
        id={id}
        path={path}
        markerEnd={markerEnd}
        style={{
          stroke: `var(${token})`,
          strokeWidth: selected || data?.destacado ? 2.6 : 1.7,
          opacity: data?.destacado || selected ? 1 : 0.8,
        }}
      />
      <EdgeLabelRenderer>
        <div
          className="fx-edge-meio nodrag nopan"
          style={{ transform: `translate(-50%, -50%) translate(${labelX}px, ${labelY}px)` }}
        >
          {rotulo ? (
            <span data-testid="fluxo-ligacao-rotulo" className="fx-edge-rotulo">
              {rotulo}
            </span>
          ) : null}
          {!data?.readOnly && data?.onInserir ? (
            <Popover open={aberto} onOpenChange={setAberto}>
              <PopoverTrigger asChild>
                <button
                  type="button"
                  className="fx-edge-mais"
                  aria-label="Inserir um passo aqui"
                  data-testid="fluxo-ligacao-mais"
                >
                  <Plus className="size-3" aria-hidden />
                </button>
              </PopoverTrigger>
              <PopoverContent side="bottom" align="center" className="fx-popover w-56 p-2">
                <p className="px-1 pb-1 text-xs font-semibold">Inserir entre os dois</p>
                <div className="grid grid-cols-5 gap-1">
                  {FLUXO_PALETTE_ORDER.filter((t) => t !== "gatilho").map((type) => {
                    const entry = FLUXO_NODE_CATALOG[type];
                    const Icon = entry.Icon;
                    return (
                      <button
                        key={type}
                        type="button"
                        title={entry.label}
                        aria-label={`Inserir ${entry.label}`}
                        className="fx-icon fx-icon--sm fx-paleta__item"
                        data-tipo={type}
                        onClick={() => {
                          setAberto(false);
                          data.onInserir?.(id, type);
                        }}
                      >
                        <Icon className="size-4" aria-hidden />
                      </button>
                    );
                  })}
                </div>
              </PopoverContent>
            </Popover>
          ) : null}
        </div>
      </EdgeLabelRenderer>
    </>
  );
});
