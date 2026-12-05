import { ArrowDown } from "lucide-react";
import { ordemDeLeitura } from "@/lib/eva/fluxos/layout";
import { getNodeCatalog, regrasDoNo, resumoDoNo } from "@/lib/eva/fluxos/node-catalog";
import type { FluxoContagens, FluxoGraph } from "@/lib/eva/fluxos/types";
import { TooltipProvider } from "@/components/ui/tooltip";
import { FluxoConteudoPasso } from "./FluxoConteudoPasso";
import "./fluxo-canvas.css";

/**
 * Item 20: no celular o Flow vira uma lista vertical, na ordem de leitura, com os números ao
 * vivo. Tocar numa caixa abre os detalhes (só leitura).
 */
export function FluxoListaCelular({
  graph,
  contagens,
  problemasPorNo,
  selectedNodeId,
  onSelectNode,
  tema,
}: {
  graph: FluxoGraph;
  contagens: FluxoContagens | null;
  problemasPorNo: Record<string, number>;
  selectedNodeId: string | null;
  onSelectNode: (id: string | null) => void;
  tema: "claro" | "escuro";
}) {
  const nos = ordemDeLeitura(graph);
  const saidas = (id: string) => graph.edges.filter((e) => e.source === id);
  const nome = (id: string) => graph.nodes.find((n) => n.id === id)?.label ?? id;

  return (
    <TooltipProvider delayDuration={150}>
      <ol
        data-testid="fluxo-canvas"
        data-modo="visualizacao"
        data-tema={tema}
        className="fx-canvas fx-lista rounded-b-[1.5rem]"
        aria-label="Passos do Flow"
      >
        {nos.map((node) => {
          const entry = getNodeCatalog(node.type);
          const Icon = entry.Icon;
          const leads = contagens?.nodes[node.id]?.leads ?? null;
          const problemas = problemasPorNo[node.id] ?? 0;
          const regras = regrasDoNo(node);
          const proximos = saidas(node.id);
          return (
            <li key={node.id}>
              <button
                type="button"
                data-testid="fluxo-no"
                data-tipo={node.type}
                data-selected={selectedNodeId === node.id ? "true" : "false"}
                data-problemas={problemas > 0 ? "true" : "false"}
                className="fx-node text-left"
                onClick={() => onSelectNode(selectedNodeId === node.id ? null : node.id)}
              >
                <div className="flex items-start gap-3">
                  <span className="fx-icon" data-tipo={node.type}>
                    <Icon className="size-4" aria-hidden />
                  </span>
                  <div className="min-w-0 flex-1">
                    <p className="fx-node__tipo">{entry.label}</p>
                    <p className="fx-node__titulo">{node.label}</p>
                    <p className="fx-node__resumo">{resumoDoNo(node)}</p>
                  </div>
                </div>
                <div className="mt-2 flex items-center gap-1.5">
                  <span className="fx-pill fx-pill--leads" data-ativo={leads ? "true" : "false"}>
                    {leads ?? "–"} agora
                  </span>
                  {problemas ? (
                    <span className="fx-pill fx-pill--alerta">{problemas} alerta</span>
                  ) : null}
                  {regras.length ? (
                    <span className="fx-pill fx-pill--regra">{regras.length} regras</span>
                  ) : null}
                </div>
              </button>
              <div className="px-1">
                <FluxoConteudoPasso node={node} />
              </div>
              {proximos.length ? (
                <p className="fx-lista__seta mt-1 flex items-center gap-1">
                  <ArrowDown className="size-3" aria-hidden />
                  {proximos
                    .map((e) =>
                      e.condition
                        ? `${e.condition === "sim" ? "sim" : "não"}: ${nome(e.target)}`
                        : nome(e.target),
                    )
                    .join(" · ")}
                </p>
              ) : null}
            </li>
          );
        })}
      </ol>
    </TooltipProvider>
  );
}
