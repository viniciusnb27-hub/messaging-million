import { memo } from "react";
import { Handle, Position, type Node, type NodeProps } from "@xyflow/react";
import { AlertTriangle, Lock, Users } from "lucide-react";
import { Tooltip, TooltipContent, TooltipTrigger } from "@/components/ui/tooltip";
import { FLOW_REGRAS, type FluxoGraphNode, type FluxoPainelPasso } from "@/lib/eva/fluxos/types";
import { getNodeCatalog, regrasDoNo, resumoDoNo } from "@/lib/eva/fluxos/node-catalog";
import { FluxoConteudoPasso } from "./FluxoConteudoPasso";

export type FluxoNodeData = {
  node: FluxoGraphNode;
  leads: number | null;
  problemas: number;
  /** Nó destacado pela simulação. */
  destacado: boolean;
  /** A bolinha da simulação está aqui agora. */
  ativo: boolean;
  /** 0 nada, 1 morno, 2 quente (mapa de calor, item 4). */
  calor: 0 | 1 | 2;
  /** Erro de validação em tempo real (item 11). */
  erro: string | null;
  readOnly: boolean;
  /** Números dos últimos 30 dias (flag eva.flow_painel_passo); só em passos de mensagem. */
  painel?: FluxoPainelPasso | null;
  onAbrirClientes?: (nodeId: string) => void;
};

export type FluxoFlowNode = Node<FluxoNodeData, "fluxo">;

/**
 * Caixa do Flow: ícone e cor do tipo, nome, uma linha de resumo, contador ao vivo (clique abre a
 * lista de clientes), cadeado das regras (explicação ao passar o mouse), alerta do Supervisor e
 * borda vermelha com o motivo quando algo está errado.
 */
export const FluxoNode = memo(function FluxoNode({ data, selected }: NodeProps<FluxoFlowNode>) {
  const {
    node,
    leads,
    problemas,
    destacado,
    ativo,
    calor,
    erro,
    readOnly,
    onAbrirClientes,
    painel,
  } = data;
  const entry = getNodeCatalog(node.type);
  const Icon = entry.Icon;
  const regras = regrasDoNo(node);
  const isCondicao = node.type === "condicao";

  return (
    <div
      data-testid="fluxo-no"
      data-tipo={node.type}
      data-selected={selected ? "true" : "false"}
      data-destacado={destacado ? "true" : "false"}
      data-ativo={ativo ? "true" : "false"}
      data-problemas={problemas > 0 ? "true" : "false"}
      data-calor={calor}
      data-erro={erro ? "true" : "false"}
      data-readonly={readOnly ? "true" : "false"}
      className="fx-node"
    >
      {node.type !== "gatilho" ? <Handle type="target" position={Position.Left} /> : null}
      {ativo ? <span className="fx-bolinha" aria-hidden /> : null}

      <div className="flex items-start gap-3">
        <span className="fx-icon" data-tipo={node.type}>
          <Icon className="size-4" aria-hidden />
        </span>
        <div className="min-w-0 flex-1">
          <p className="fx-node__tipo">{entry.label}</p>
          <p className="fx-node__titulo">{node.label}</p>
          <p
            className="fx-node__resumo"
            data-testid={node.type === "agente" ? "fluxo-no-agente" : undefined}
          >
            {resumoDoNo(node)}
          </p>
        </div>
      </div>

      <FluxoConteudoPasso node={node} />

      {painel && node.type === "mensagem" ? (
        <div
          data-testid="fluxo-no-painel"
          className="mt-2 grid grid-cols-4 gap-1 text-center text-[0.65rem] leading-tight"
          aria-label="Últimos 30 dias neste passo"
        >
          {(
            [
              ["enviadas", "saíram"],
              ["respondidas", "responderam"],
              ["sair", "pediram SAIR"],
              ["compraram", "compraram"],
            ] as const
          ).map(([chave, rotulo]) => (
            <button
              key={chave}
              type="button"
              data-testid={`fluxo-no-painel-${chave}`}
              className="rounded-md px-1 py-0.5 hover:bg-primary/[0.08]"
              title={`${rotulo} em 30 dias. Clique para ver a lista deste passo.`}
              onClick={(event) => {
                event.stopPropagation();
                onAbrirClientes?.(node.id);
              }}
            >
              <span className="block text-xs font-semibold tabular-nums">{painel[chave]}</span>
              <span className="block opacity-70">{rotulo}</span>
            </button>
          ))}
        </div>
      ) : null}

      <div className="mt-3 flex items-center justify-between gap-2">
        <Tooltip>
          <TooltipTrigger asChild>
            <button
              type="button"
              data-testid="fluxo-no-leads"
              data-ativo={leads ? "true" : "false"}
              className="fx-pill fx-pill--leads"
              aria-label={`${leads ?? 0} agora neste passo; abre a lista`}
              onClick={(event) => {
                event.stopPropagation();
                onAbrirClientes?.(node.id);
              }}
            >
              <Users className="size-3" aria-hidden />
              {leads ?? "–"} agora
            </button>
          </TooltipTrigger>
          <TooltipContent side="bottom" className="fx-dica text-xs">
            Quem está neste passo agora. Clique para ver a lista.
          </TooltipContent>
        </Tooltip>
        <div className="flex items-center gap-1.5">
          {problemas > 0 ? (
            <Tooltip>
              <TooltipTrigger asChild>
                <span data-testid="fluxo-no-alerta" className="fx-pill fx-pill--alerta">
                  <AlertTriangle className="size-3" aria-hidden />
                  {problemas}
                </span>
              </TooltipTrigger>
              <TooltipContent side="top" className="fx-dica text-xs">
                {problemas === 1
                  ? "1 pessoa com problema neste passo, apontado pelo Supervisor. Clique na caixa para ver."
                  : `${problemas} pessoas com problema neste passo, apontadas pelo Supervisor. Clique na caixa para ver.`}
              </TooltipContent>
            </Tooltip>
          ) : null}
          {regras.length ? (
            <Tooltip>
              <TooltipTrigger asChild>
                <button
                  type="button"
                  data-testid="fluxo-no-regras"
                  aria-label={`${regras.length} regras valem neste passo`}
                  className="fx-pill fx-pill--regra"
                  onClick={(event) => event.stopPropagation()}
                >
                  <Lock className="size-3" aria-hidden />
                  {regras.length}
                </button>
              </TooltipTrigger>
              <TooltipContent side="top" className="fx-dica">
                <p className="mb-1 text-xs font-semibold">Regras que valem aqui</p>
                <ul className="space-y-1 text-xs leading-5">
                  {regras.map((key) => (
                    <li key={key}>
                      <span className="font-medium">{FLOW_REGRAS[key].titulo}.</span>{" "}
                      <span className="opacity-80">{FLOW_REGRAS[key].explicacao}</span>
                    </li>
                  ))}
                </ul>
              </TooltipContent>
            </Tooltip>
          ) : null}
        </div>
      </div>

      {erro ? (
        <p data-testid="fluxo-no-erro" className="fx-node__erro">
          {erro}
        </p>
      ) : null}

      {node.type !== "fim" && !isCondicao ? (
        <Handle type="source" position={Position.Right} className="fx-handle--saida" />
      ) : null}
      {isCondicao ? (
        <>
          <Handle
            type="source"
            id="sim"
            position={Position.Right}
            style={{ top: "35%" }}
            className="fx-handle--sim"
          />
          <span className="fx-cond-rotulo fx-cond-rotulo--sim" style={{ top: "35%" }}>
            sim
          </span>
          <Handle
            type="source"
            id="nao"
            position={Position.Right}
            style={{ top: "72%" }}
            className="fx-handle--nao"
          />
          <span className="fx-cond-rotulo fx-cond-rotulo--nao" style={{ top: "72%" }}>
            não
          </span>
        </>
      ) : null}
    </div>
  );
});

export type TrilhoNodeData = { chave: string; label: string; width: number; height: number };
export type TrilhoFlowNode = Node<TrilhoNodeData, "trilho">;

/** Trilho colorido por bloco (Entrada, Venda, Cliente, Cobrança, Encerrado) atrás das caixas. */
export const TrilhoNode = memo(function TrilhoNode({ data }: NodeProps<TrilhoFlowNode>) {
  return (
    <div
      data-testid="fluxo-trilho"
      data-trilho={data.chave}
      className="fx-trilho"
      style={{ width: data.width, height: data.height }}
    >
      <span className="fx-trilho__rotulo">{data.label}</span>
    </div>
  );
});
