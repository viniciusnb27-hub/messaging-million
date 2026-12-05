import { useMemo } from "react";
import { AlertTriangle } from "lucide-react";
import { ordemDeLeitura } from "@/lib/eva/fluxos/layout";
import { getNodeCatalog } from "@/lib/eva/fluxos/node-catalog";
import type { FluxoGraph, FluxoPainelPasso } from "@/lib/eva/fluxos/types";
import { previaDoTexto, useConteudoDoPasso } from "@/lib/eva/fluxos/conteudo-passos";
import { cn } from "@/lib/utils";

/** Uma linha com o texto da mensagem ou o agente do passo, para achar o passo certo na lista. */
function ResumoCurtoDoPasso({ node }: { node: { id: string; type: string } }) {
  const conteudo = useConteudoDoPasso(node.id);
  const linha =
    node.type === "mensagem"
      ? previaDoTexto(conteudo?.texto, 60)
      : node.type === "agente" && conteudo?.agente
        ? `${conteudo.agente.nome} · ${conteudo.agente.modelo ?? "modelo padrão"}`
        : "";
  if (!linha) return null;
  return (
    <p
      data-testid="fluxo-lista-conteudo"
      className="ml-9 mb-1 truncate pr-2 text-[0.65rem] text-muted-foreground"
      title={conteudo?.texto ?? linha}
    >
      {linha}
    </p>
  );
}

/**
 * Lista dos passos na ordem do Flow, ao lado do canvas. Um clique seleciona e leva o canvas até
 * o passo; clique duplo abre o editor completo. Serve para achar um passo sem caçar no desenho.
 */
export function FluxoListaPassos({
  graph,
  selectedNodeId,
  errosPorNo,
  painelPorNo,
  onAbrirClientes,
  onSelecionar,
  onAbrirEditor,
  className,
}: {
  graph: FluxoGraph;
  selectedNodeId: string | null;
  errosPorNo: Record<string, string>;
  /** Números dos últimos 30 dias por passo (flag eva.flow_painel_passo). */
  painelPorNo?: Record<string, FluxoPainelPasso>;
  /** Clique no número: abre a lista de leads daquele passo. */
  onAbrirClientes?: (nodeId: string) => void;
  onSelecionar: (nodeId: string) => void;
  onAbrirEditor: (nodeId: string) => void;
  className?: string;
}) {
  const passos = useMemo(() => ordemDeLeitura(graph), [graph]);
  return (
    <nav
      data-testid="fluxo-lista-passos"
      aria-label="Passos do Flow"
      className={cn("eva-panel-soft flex flex-col overflow-hidden rounded-[1.25rem]", className)}
    >
      <p className="border-b border-border/50 px-3 py-2 text-[0.65rem] font-semibold uppercase tracking-[0.16em] text-muted-foreground">
        Passos ({passos.length})
      </p>
      <ol className="min-h-0 flex-1 space-y-0.5 overflow-y-auto p-1.5">
        {passos.map((node, indice) => {
          const entry = getNodeCatalog(node.type);
          const Icon = entry.Icon;
          const selecionado = selectedNodeId === node.id;
          return (
            <li key={node.id}>
              <button
                type="button"
                data-testid="fluxo-lista-passo"
                data-selected={selecionado ? "true" : "false"}
                aria-current={selecionado ? "step" : undefined}
                title={`${entry.label}: ${node.label}. Clique duplo abre o editor.`}
                onClick={() => onSelecionar(node.id)}
                onDoubleClick={() => onAbrirEditor(node.id)}
                className={cn(
                  "flex w-full items-center gap-2 rounded-lg px-2 py-1.5 text-left text-xs transition hover:bg-primary/[0.06]",
                  selecionado && "bg-primary/[0.12] font-semibold text-foreground",
                )}
              >
                <span className="w-5 shrink-0 text-right tabular-nums text-muted-foreground">
                  {indice + 1}
                </span>
                <span className="fx-icon fx-icon--sm" data-tipo={node.type}>
                  <Icon className="size-3.5" aria-hidden />
                </span>
                <span className="min-w-0 flex-1 truncate">{node.label}</span>
                {errosPorNo[node.id] ? (
                  <AlertTriangle
                    className="size-3.5 shrink-0 text-destructive"
                    aria-label="Passo com erro"
                  />
                ) : null}
              </button>
              <ResumoCurtoDoPasso node={node} />
              {painelPorNo?.[node.id] && node.type === "mensagem" ? (
                <button
                  type="button"
                  data-testid="fluxo-lista-painel"
                  className="ml-9 mt-0.5 mb-1 rounded px-1 text-[0.65rem] tabular-nums text-muted-foreground hover:bg-primary/[0.08]"
                  title="Últimos 30 dias. Clique para ver os leads deste passo."
                  onClick={() => onAbrirClientes?.(node.id)}
                >
                  {painelPorNo[node.id].agora} agora · {painelPorNo[node.id].enviadas} saíram ·{" "}
                  {painelPorNo[node.id].respondidas} resp. · {painelPorNo[node.id].sair} SAIR ·{" "}
                  {painelPorNo[node.id].compraram} compraram
                </button>
              ) : null}
            </li>
          );
        })}
      </ol>
    </nav>
  );
}
