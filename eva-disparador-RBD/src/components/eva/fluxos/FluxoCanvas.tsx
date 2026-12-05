import {
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
  type DragEvent,
  type KeyboardEvent,
} from "react";
import {
  Background,
  BackgroundVariant,
  MarkerType,
  MiniMap,
  Panel,
  ReactFlow,
  ReactFlowProvider,
  useEdgesState,
  useNodesState,
  useReactFlow,
  useStore,
  type Connection,
  type EdgeChange,
  type Node,
  type NodeChange,
} from "@xyflow/react";
import { Boxes, Crosshair, ListTree, Maximize2, ZoomIn, ZoomOut } from "lucide-react";
import "@xyflow/react/dist/style.css";
import "./fluxo-canvas.css";
import {
  AlertDialog,
  AlertDialogAction,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/components/ui/alert-dialog";
import { TooltipProvider } from "@/components/ui/tooltip";
import { criarNo, getNodeCatalog } from "@/lib/eva/fluxos/node-catalog";
import { formatarConversao } from "@/lib/eva/fluxos/graph-utils";
import { ordemDeLeitura } from "@/lib/eva/fluxos/layout";
import {
  CAIXA_ALTURA,
  CAIXA_LARGURA,
  ZOOM_LEGIVEL,
  ZOOM_MAX,
  ZOOM_MIN,
  alturaIdeal,
  areaVisivel,
  cabeNaTela,
  centralizarEm,
  encaixar,
  focarNoPasso,
  limitesDosPassos,
  vizinhoNaDirecao,
  visaoInicial,
  zoomEmTorno,
  type Direcao,
  type Retangulo,
  type Visao,
} from "@/lib/eva/fluxos/viewport";
import type {
  FluxoContagens,
  FluxoGraph,
  FluxoGraphEdge,
  FluxoGraphNode,
  FluxoPainelPasso,
  FluxoNodeType,
} from "@/lib/eva/fluxos/types";
import { FluxoEdge, type FluxoFlowEdge } from "./FluxoEdge";
import { FluxoNode, TrilhoNode, type FluxoFlowNode, type TrilhoFlowNode } from "./FluxoNode";
import { FluxoListaPassos } from "./FluxoListaPassos";
import { usePreferenciaLocal } from "./tela-cheia";
import { FLUXO_DRAG_TYPE, FluxoPalette } from "./FluxoPalette";

export type FluxoCanvasProps = {
  /** Muda a chave quando troca de Flow, para o canvas reencaixar a visão. */
  flowKey: string;
  graph: FluxoGraph;
  contagens: FluxoContagens | null;
  /** Quantos problemas do Supervisor por nó. */
  problemasPorNo: Record<string, number>;
  /** Erro de validação por nó (item 11). */
  errosPorNo: Record<string, string>;
  /** Mapa de calor por nó (item 4). */
  calorPorNo: Record<string, 0 | 1 | 2>;
  /** Nós do caminho da última simulação. */
  destacados: ReadonlySet<string>;
  /** Nó em que a bolinha da simulação está agora. */
  noAtivo: string | null;
  tema: "claro" | "escuro";
  readOnly: boolean;
  selectedNodeId: string | null;
  onSelectNode: (nodeId: string | null) => void;
  onGraphChange: (graph: FluxoGraph) => void;
  onAbrirClientes?: (nodeId: string) => void;
  /** Clique duplo ou Enter no passo: abre o editor completo. */
  onAbrirEditor?: (nodeId: string) => void;
  /** Muda quando o auto-layout roda, para o canvas reencaixar a visão no novo desenho. */
  reencaixarKey?: number;
  onDesfazer?: () => void;
  onRefazer?: () => void;
  /** Painel por passo (flag eva.flow_painel_passo); vazio = desligado. */
  painelPorNo?: Record<string, FluxoPainelPasso>;
  /** Editor em tela cheia: o canvas ocupa toda a altura e reencaixa a visão ao entrar. */
  telaCheia?: boolean;
  className?: string;
};

const nodeTypes = { fluxo: FluxoNode, trilho: TrilhoNode };
const edgeTypes = { fluxo: FluxoEdge };
/** Zoom/posição de cada Flow nesta sessão: voltar a um Flow reabre onde o dono estava. */
const visoesPorFluxo = new Map<string, Visao>();
const TECLAS_DE_SETA: Record<string, Direcao> = {
  ArrowLeft: "esquerda",
  ArrowRight: "direita",
  ArrowUp: "cima",
  ArrowDown: "baixo",
};
const SETA = { type: MarkerType.ArrowClosed, width: 16, height: 16 } as const;

type AnyNode = FluxoFlowNode | TrilhoFlowNode;

function dadosBase(node: FluxoGraphNode, readOnly: boolean): FluxoFlowNode["data"] {
  return {
    node,
    leads: null,
    problemas: 0,
    destacado: false,
    ativo: false,
    calor: 0,
    erro: null,
    readOnly,
  };
}

function toFlowNodes(graph: FluxoGraph, readOnly: boolean): AnyNode[] {
  const nodes: AnyNode[] = graph.nodes.map((node) => ({
    id: node.id,
    type: "fluxo" as const,
    position: node.position,
    data: dadosBase(node, readOnly),
    draggable: !readOnly,
    connectable: !readOnly,
    deletable: !readOnly,
  }));
  if (graph.trilhos?.length) {
    const ys = graph.nodes.map((n) => n.position.y);
    const top = (ys.length ? Math.min(...ys) : 0) - 70;
    const bottom = (ys.length ? Math.max(...ys) : 400) + 190;
    for (const trilho of graph.trilhos) {
      nodes.unshift({
        id: `trilho:${trilho.key}`,
        type: "trilho" as const,
        position: { x: trilho.x - 20, y: top },
        data: { chave: trilho.key, label: trilho.label, width: trilho.width, height: bottom - top },
        draggable: false,
        selectable: false,
        connectable: false,
        deletable: false,
        focusable: false,
        zIndex: -1,
      });
    }
  }
  return nodes;
}

function edgeBase(
  edge: FluxoGraphEdge,
  origem: FluxoGraphNode | undefined,
  readOnly: boolean,
): FluxoFlowEdge {
  return {
    id: edge.id,
    type: "fluxo" as const,
    source: edge.source,
    target: edge.target,
    sourceHandle: edge.condition ?? null,
    deletable: !readOnly,
    markerEnd: SETA,
    data: {
      condition: edge.condition,
      conversao: null,
      cor: origem ? getNodeCatalog(origem.type).style.cor : "--fx-edge",
      destacado: false,
      readOnly,
    },
  };
}

function toFlowEdges(graph: FluxoGraph, readOnly: boolean): FluxoFlowEdge[] {
  const porId = new Map(graph.nodes.map((n) => [n.id, n]));
  return graph.edges.map((edge) => edgeBase(edge, porId.get(edge.source), readOnly));
}

function fromFlow(nodes: AnyNode[], edges: FluxoFlowEdge[], base: FluxoGraph): FluxoGraph {
  const graphNodes: FluxoGraphNode[] = nodes
    .filter((n): n is FluxoFlowNode => n.type === "fluxo")
    .map((n) => ({ ...n.data.node, position: { x: n.position.x, y: n.position.y } }));
  const graphEdges: FluxoGraphEdge[] = edges.map((e) => ({
    id: e.id,
    source: e.source,
    target: e.target,
    ...(e.data?.condition ? { condition: e.data.condition } : {}),
  }));
  return { ...base, nodes: graphNodes, edges: graphEdges };
}

const novoIdLigacao = () => `e-${Date.now().toString(36)}-${Math.floor(Math.random() * 1000)}`;

function CanvasInterno(props: FluxoCanvasProps) {
  const {
    flowKey,
    graph,
    contagens,
    problemasPorNo,
    errosPorNo,
    calorPorNo,
    destacados,
    noAtivo,
    tema,
    readOnly,
    selectedNodeId,
    onSelectNode,
    onGraphChange,
    onAbrirClientes,
    onAbrirEditor,
    reencaixarKey,
    onDesfazer,
    onRefazer,
    telaCheia = false,
    painelPorNo,
  } = props;
  const [nodes, setNodes, onNodesChangeBase] = useNodesState<AnyNode>(toFlowNodes(graph, readOnly));
  const [edges, setEdges, onEdgesChangeBase] = useEdgesState<FluxoFlowEdge>(
    toFlowEdges(graph, readOnly),
  );
  const { screenToFlowPosition, setViewport, getViewport } = useReactFlow();
  const largura = useStore((st) => st.width);
  const altura = useStore((st) => st.height);
  const transform = useStore((st) => st.transform);
  const [listaAberta, setListaAberta] = usePreferenciaLocal(
    "eva:fluxo:lista-passos-aberta",
    () => typeof window !== "undefined" && window.innerWidth >= 1536,
  );
  const [paletaAberta, setPaletaAberta] = usePreferenciaLocal(
    "eva:fluxo:biblioteca-aberta",
    () => true,
  );
  const [removendo, setRemovendo] = useState<string[] | null>(null);
  const visaoAplicada = useRef<string | null>(null);
  const wrapper = useRef<HTMLDivElement>(null);
  const ultimoEmitido = useRef<FluxoGraph | null>(null);
  const areaDeTransferencia = useRef<FluxoGraphNode[]>([]);

  // O pai é a fonte da verdade: quando o grafo vem de fora (troca de Flow, versão, painel
  // lateral, desfazer), o canvas se realinha. O que o próprio canvas emitiu não volta a ser aplicado.
  useEffect(() => {
    if (ultimoEmitido.current === graph) return;
    setNodes(toFlowNodes(graph, readOnly));
    setEdges(toFlowEdges(graph, readOnly));
  }, [graph, readOnly, setNodes, setEdges]);

  // Retângulos dos passos no "mundo" do canvas; usa o tamanho medido quando já existe.
  const retangulosDoGrafo = useCallback(
    (): (Retangulo & { id: string })[] =>
      graph.nodes.map((n) => {
        const medido = nodes.find((x) => x.id === n.id)?.measured;
        return {
          id: n.id,
          x: n.position.x,
          y: n.position.y,
          width: medido?.width ?? CAIXA_LARGURA,
          height: medido?.height ?? CAIXA_ALTURA,
        };
      }),
    [graph.nodes, nodes],
  );
  const retangulos = useMemo(() => retangulosDoGrafo(), [retangulosDoGrafo]);
  const tela = useMemo(() => ({ width: largura, height: altura }), [largura, altura]);
  const limites = useMemo(() => limitesDosPassos(retangulos), [retangulos]);
  const visao = useMemo<Visao>(
    () => ({ x: transform[0], y: transform[1], zoom: transform[2] }),
    [transform],
  );
  const cabe = cabeNaTela(limites, visao, tela);

  const irPara = useCallback(
    (alvo: Visao, animar = true) => void setViewport(alvo, { duration: animar ? 250 : 0 }),
    [setViewport],
  );

  // Ao abrir (ou trocar de) Flow: volta ao zoom lembrado nesta sessão ou abre legível, no gatilho.
  useEffect(() => {
    if (!largura || !altura || visaoAplicada.current === flowKey) return;
    visaoAplicada.current = flowKey;
    const lembrada = visoesPorFluxo.get(flowKey);
    if (lembrada) return irPara(lembrada, false);
    const rects = retangulosDoGrafo();
    const primeiro = rects.find((r) => graph.nodes.find((n) => n.id === r.id)?.type === "gatilho");
    let inicial = visaoInicial(rects, primeiro ?? rects[0], tela);
    const pedido = rects.find((r) => r.id === selectedNodeId);
    if (pedido) inicial = focarNoPasso(pedido, tela, inicial.zoom);
    irPara(inicial, false);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [flowKey, largura, altura]);

  // Depois do "Organizar", encaixa o novo desenho (sempre na escala legível).
  const reencaixeFeito = useRef(reencaixarKey);
  useEffect(() => {
    if (reencaixeFeito.current === reencaixarKey) return;
    reencaixeFeito.current = reencaixarKey;
    const rects = retangulosDoGrafo();
    const primeiro = rects.find((r) => graph.nodes.find((n) => n.id === r.id)?.type === "gatilho");
    irPara(visaoInicial(rects, primeiro ?? rects[0], tela));
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [reencaixarKey]);

  const zoomRelativo = useCallback(
    (fator: number) => irPara(zoomEmTorno(getViewport(), tela, fator)),
    [irPara, getViewport, tela],
  );

  const ajustarATela = useCallback(() => {
    if (!limites) return;
    irPara(encaixar(limites, tela).visao);
  }, [limites, tela, irPara]);

  // Ao entrar em tela cheia, "ajustar à tela" assim que o canvas ganha o novo tamanho.
  const ajusteDaTelaCheia = useRef<{ largura: number; altura: number } | null>(null);
  const telaCheiaAnterior = useRef(telaCheia);
  useEffect(() => {
    if (telaCheiaAnterior.current === telaCheia) return;
    telaCheiaAnterior.current = telaCheia;
    ajusteDaTelaCheia.current = telaCheia ? { largura, altura } : null;
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [telaCheia]);
  useEffect(() => {
    const pendente = ajusteDaTelaCheia.current;
    if (!pendente || !telaCheia || !limites) return;
    if (pendente.largura === largura && pendente.altura === altura) return;
    ajusteDaTelaCheia.current = null;
    ajustarATela();
  }, [telaCheia, largura, altura, limites, ajustarATela]);

  const focarNo = useCallback(
    (nodeId: string | null) => {
      const alvo = retangulos.find((r) => r.id === nodeId);
      if (alvo) irPara(focarNoPasso(alvo, tela, getViewport().zoom));
    },
    [retangulos, tela, irPara, getViewport],
  );

  /** Só move a visão se o passo saiu da tela (navegação pelo teclado). */
  const garantirVisivel = useCallback(
    (nodeId: string) => {
      const alvo = retangulos.find((r) => r.id === nodeId);
      if (!alvo) return;
      const a = areaVisivel(getViewport(), tela);
      const dentro =
        alvo.x >= a.x &&
        alvo.y >= a.y &&
        alvo.x + alvo.width <= a.x + a.width &&
        alvo.y + alvo.height <= a.y + a.height;
      if (!dentro) irPara(focarNoPasso(alvo, tela, getViewport().zoom));
    },
    [retangulos, tela, irPara, getViewport],
  );

  // A seleção pode vir de fora (lista de passos, painel, URL): o canvas acompanha.
  useEffect(() => {
    setNodes((atuais) => {
      const alvo = atuais.find((n) => n.id === selectedNodeId);
      const mudou = selectedNodeId
        ? Boolean(alvo) && !alvo?.selected
        : atuais.some((n) => n.selected);
      if (!mudou) return atuais;
      return atuais.map((n) => ({ ...n, selected: n.id === selectedNodeId }));
    });
  }, [selectedNodeId, setNodes]);

  const selecionarEFocar = useCallback(
    (nodeId: string) => {
      onSelectNode(nodeId);
      focarNo(nodeId);
    },
    [onSelectNode, focarNo],
  );

  const emitir = useCallback(
    (proximosNodes: AnyNode[], proximasEdges: FluxoFlowEdge[]) => {
      const novo = fromFlow(proximosNodes, proximasEdges, graph);
      ultimoEmitido.current = novo;
      onGraphChange(novo);
    },
    [graph, onGraphChange],
  );

  const removerSelecionados = useCallback(
    (ids: readonly string[]) => {
      const fora = new Set(ids);
      const proximosNos = nodes.filter((n) => !fora.has(n.id));
      const proximasLigacoes = edges.filter((e) => !fora.has(e.source) && !fora.has(e.target));
      setNodes(proximosNos);
      setEdges(proximasLigacoes);
      emitir(proximosNos, proximasLigacoes);
      onSelectNode(null);
    },
    [nodes, edges, setNodes, setEdges, emitir, onSelectNode],
  );

  const onNodesChange = useCallback(
    (changes: NodeChange<AnyNode>[]) => {
      onNodesChangeBase(changes);
      const selecoes = changes.filter((c) => c.type === "select");
      const ligou = selecoes.find((c) => c.type === "select" && c.selected);
      if (ligou) onSelectNode(ligou.id);
      else if (selecoes.some((c) => c.id === selectedNodeId)) onSelectNode(null);
      if (changes.some((c) => c.type === "remove")) {
        const removidos = new Set(changes.filter((c) => c.type === "remove").map((c) => c.id));
        emitir(
          nodes.filter((n) => !removidos.has(n.id)),
          edges.filter((e) => !removidos.has(e.source) && !removidos.has(e.target)),
        );
        if (selectedNodeId && removidos.has(selectedNodeId)) onSelectNode(null);
      }
    },
    [onNodesChangeBase, onSelectNode, selectedNodeId, nodes, edges, emitir],
  );

  const onEdgesChange = useCallback(
    (changes: EdgeChange<FluxoFlowEdge>[]) => {
      onEdgesChangeBase(changes);
      if (changes.some((c) => c.type === "remove")) {
        const removidas = new Set(changes.filter((c) => c.type === "remove").map((c) => c.id));
        emitir(
          nodes,
          edges.filter((e) => !removidas.has(e.id)),
        );
      }
    },
    [onEdgesChangeBase, nodes, edges, emitir],
  );

  const onNodeDragStop = useCallback(() => emitir(nodes, edges), [emitir, nodes, edges]);

  const onConnect = useCallback(
    (connection: Connection) => {
      if (readOnly || !connection.source || !connection.target) return;
      if (connection.source === connection.target) return;
      const condition =
        connection.sourceHandle === "sim" || connection.sourceHandle === "nao"
          ? connection.sourceHandle
          : undefined;
      // Uma condição tem uma saída "sim" e uma "não": ligar de novo substitui a anterior.
      const semRepetida = edges.filter(
        (e) =>
          !(e.source === connection.source && (e.data?.condition ?? null) === (condition ?? null)),
      );
      const origem = nodes.find(
        (n): n is FluxoFlowNode => n.id === connection.source && n.type === "fluxo",
      );
      const nova = edgeBase(
        { id: novoIdLigacao(), source: connection.source, target: connection.target, condition },
        origem?.data.node,
        readOnly,
      );
      const proximas = [...semRepetida, nova];
      setEdges(proximas);
      emitir(nodes, proximas);
    },
    [readOnly, edges, nodes, setEdges, emitir],
  );

  const inserirNos = useCallback(
    (
      novos: FluxoGraphNode[],
      novasLigacoes: FluxoFlowEdge[] = [],
      ligacoesRemovidas: string[] = [],
    ) => {
      const proximosNos: AnyNode[] = [
        ...nodes.map((n) => ({ ...n, selected: false })),
        ...novos.map((novo, i) => ({
          id: novo.id,
          type: "fluxo" as const,
          position: novo.position,
          data: dadosBase(novo, readOnly),
          selected: i === novos.length - 1,
        })),
      ];
      const remover = new Set(ligacoesRemovidas);
      const proximasLigacoes = [...edges.filter((e) => !remover.has(e.id)), ...novasLigacoes];
      setNodes(proximosNos);
      setEdges(proximasLigacoes);
      emitir(proximosNos, proximasLigacoes);
      const ultimo = novos.at(-1);
      if (ultimo) onSelectNode(ultimo.id);
    },
    [nodes, edges, readOnly, setNodes, setEdges, emitir, onSelectNode],
  );

  const adicionarNo = useCallback(
    (type: FluxoNodeType, position?: { x: number; y: number }) => {
      if (readOnly) return;
      const rect = wrapper.current?.getBoundingClientRect();
      const centro =
        position ??
        screenToFlowPosition({
          x: (rect?.left ?? 0) + (rect?.width ?? 800) / 2,
          y: (rect?.top ?? 0) + (rect?.height ?? 500) / 2,
        });
      inserirNos([criarNo(type, { x: Math.round(centro.x) - 120, y: Math.round(centro.y) - 40 })]);
    },
    [readOnly, screenToFlowPosition, inserirNos],
  );

  // Item 7: "+" no meio da seta insere um passo entre os dois.
  const inserirEntre = useCallback(
    (edgeId: string, type: FluxoNodeType) => {
      const ligacao = edges.find((e) => e.id === edgeId);
      if (!ligacao || readOnly) return;
      const origem = nodes.find(
        (n): n is FluxoFlowNode => n.id === ligacao.source && n.type === "fluxo",
      );
      const destino = nodes.find(
        (n): n is FluxoFlowNode => n.id === ligacao.target && n.type === "fluxo",
      );
      if (!origem || !destino) return;
      const novo = criarNo(type, {
        x: Math.round((origem.position.x + destino.position.x) / 2),
        y: Math.round((origem.position.y + destino.position.y) / 2) + 90,
      });
      const entrada = edgeBase(
        {
          id: novoIdLigacao(),
          source: ligacao.source,
          target: novo.id,
          condition: ligacao.data?.condition,
        },
        origem.data.node,
        readOnly,
      );
      const saida =
        type === "condicao" || type === "fim"
          ? []
          : [
              edgeBase(
                { id: novoIdLigacao(), source: novo.id, target: ligacao.target },
                novo,
                readOnly,
              ),
            ];
      inserirNos([novo], [entrada, ...saida], [edgeId]);
    },
    [edges, nodes, readOnly, inserirNos],
  );

  const onDrop = useCallback(
    (event: DragEvent<HTMLDivElement>) => {
      event.preventDefault();
      const type = event.dataTransfer.getData(FLUXO_DRAG_TYPE) as FluxoNodeType;
      if (!type) return;
      adicionarNo(type, screenToFlowPosition({ x: event.clientX, y: event.clientY }));
    },
    [adicionarNo, screenToFlowPosition],
  );

  const onDragOver = useCallback((event: DragEvent<HTMLDivElement>) => {
    event.preventDefault();
    event.dataTransfer.dropEffect = "move";
  }, []);

  // Item 9: Ctrl+Z / Ctrl+Y, copiar e colar (Ctrl+C / Ctrl+V), duplicar (Ctrl+D).
  // Também: setas navegam entre passos, Enter abre o editor, Delete remove (com confirmação).
  const onKeyDown = useCallback(
    (event: KeyboardEvent<HTMLDivElement>) => {
      if (readOnly) return;
      const alvo = event.target as HTMLElement;
      if (alvo.tagName === "INPUT" || alvo.tagName === "TEXTAREA" || alvo.isContentEditable) return;
      if (alvo.closest('[role="dialog"], [role="alertdialog"]')) return;
      const mod = event.ctrlKey || event.metaKey;
      if (!mod) {
        const direcao = TECLAS_DE_SETA[event.key];
        if (direcao) {
          event.preventDefault();
          const passos = retangulos.filter((r) =>
            nodes.some((n) => n.id === r.id && n.type === "fluxo"),
          );
          const proximo = selectedNodeId
            ? vizinhoNaDirecao(passos, selectedNodeId, direcao)
            : (ordemDeLeitura(graph)[0]?.id ?? null);
          if (proximo) {
            onSelectNode(proximo);
            garantirVisivel(proximo);
          }
        } else if (event.key === "Enter" && selectedNodeId && alvo.tagName !== "BUTTON") {
          event.preventDefault();
          onAbrirEditor?.(selectedNodeId);
        } else if (event.key === "Delete" || event.key === "Backspace") {
          event.preventDefault();
          const ids = nodes
            .filter((n) => n.type === "fluxo" && (n.selected || n.id === selectedNodeId))
            .map((n) => n.id);
          if (ids.length) setRemovendo(ids);
          else if (edges.some((e) => e.selected)) {
            const proximas = edges.filter((e) => !e.selected);
            setEdges(proximas);
            emitir(nodes, proximas);
          }
        }
        return;
      }
      const tecla = event.key.toLowerCase();
      if (tecla === "z" && !event.shiftKey) {
        event.preventDefault();
        onDesfazer?.();
      } else if (tecla === "y" || (tecla === "z" && event.shiftKey)) {
        event.preventDefault();
        onRefazer?.();
      } else if (tecla === "c") {
        areaDeTransferencia.current = nodes
          .filter((n): n is FluxoFlowNode => n.type === "fluxo" && Boolean(n.selected))
          .map((n) => ({ ...n.data.node, position: { ...n.position } }));
      } else if (tecla === "v" || tecla === "d") {
        event.preventDefault();
        const origem =
          tecla === "d"
            ? nodes
                .filter((n): n is FluxoFlowNode => n.type === "fluxo" && Boolean(n.selected))
                .map((n) => ({ ...n.data.node, position: { ...n.position } }))
            : areaDeTransferencia.current;
        if (!origem.length) return;
        inserirNos(
          origem
            .filter((n) => n.type !== "gatilho")
            .map((n) =>
              criarNo(
                n.type,
                { x: n.position.x + 40, y: n.position.y + 60 },
                {
                  label: n.label,
                  config: structuredClone(n.config) as never,
                },
              ),
            ),
        );
      }
    },
    [
      readOnly,
      nodes,
      edges,
      retangulos,
      graph,
      selectedNodeId,
      inserirNos,
      setEdges,
      emitir,
      onSelectNode,
      garantirVisivel,
      onAbrirEditor,
      onDesfazer,
      onRefazer,
    ],
  );

  // Decoração ao vivo (contadores, alertas, calor, erro, destaque, seleção) sem mexer no estado base.
  const nodesExibidos = useMemo<AnyNode[]>(
    () =>
      nodes.map((n) =>
        n.type === "fluxo"
          ? {
              ...n,
              selected: Boolean(n.selected) || n.id === selectedNodeId,
              data: {
                ...n.data,
                readOnly,
                leads: contagens?.nodes[n.id]?.leads ?? null,
                problemas: problemasPorNo[n.id] ?? 0,
                erro: errosPorNo[n.id] ?? null,
                calor: calorPorNo[n.id] ?? 0,
                destacado: destacados.has(n.id),
                ativo: noAtivo === n.id,
                onAbrirClientes,
                painel: painelPorNo?.[n.id] ?? null,
              },
            }
          : n,
      ),
    [
      nodes,
      selectedNodeId,
      readOnly,
      contagens,
      problemasPorNo,
      errosPorNo,
      calorPorNo,
      destacados,
      noAtivo,
      onAbrirClientes,
      painelPorNo,
    ],
  );

  const edgesExibidas = useMemo<FluxoFlowEdge[]>(
    () =>
      edges.map((e) => ({
        ...e,
        data: {
          ...(e.data as NonNullable<FluxoFlowEdge["data"]>),
          readOnly,
          conversao: formatarConversao(contagens?.edges[e.id]?.conversao),
          destacado: destacados.has(e.source) && destacados.has(e.target),
          onInserir: readOnly ? undefined : inserirEntre,
        },
      })),
    [edges, contagens, destacados, readOnly, inserirEntre],
  );

  return (
    <div
      ref={wrapper}
      data-testid="fluxo-canvas"
      data-modo={readOnly ? "visualizacao" : "edicao"}
      data-tema={tema}
      className="fx-canvas flex h-full w-full"
      tabIndex={0}
      onKeyDown={onKeyDown}
    >
      {!readOnly && paletaAberta ? (
        <FluxoPalette onAdicionar={(type) => adicionarNo(type)} className="m-3 shrink-0" />
      ) : null}
      {!readOnly && listaAberta ? (
        <FluxoListaPassos
          graph={graph}
          selectedNodeId={selectedNodeId}
          errosPorNo={errosPorNo}
          painelPorNo={painelPorNo}
          onAbrirClientes={onAbrirClientes}
          onSelecionar={selecionarEFocar}
          onAbrirEditor={(id) => {
            onSelectNode(id);
            onAbrirEditor?.(id);
          }}
          className="my-3 ml-0 mr-0 w-52 shrink-0"
        />
      ) : null}
      <div className="relative min-w-0 flex-1">
        <ReactFlow
          nodes={nodesExibidos}
          edges={edgesExibidas}
          nodeTypes={nodeTypes}
          edgeTypes={edgeTypes}
          onNodesChange={onNodesChange}
          onEdgesChange={onEdgesChange}
          onNodeDragStop={onNodeDragStop}
          onConnect={onConnect}
          onPaneClick={() => onSelectNode(null)}
          onNodeClick={() => wrapper.current?.focus({ preventScroll: true })}
          onNodeDoubleClick={(_, node) => {
            if (node.type !== "fluxo") return;
            onSelectNode(node.id);
            onAbrirEditor?.(node.id);
          }}
          onMoveEnd={(_, vp) => visoesPorFluxo.set(flowKey, vp)}
          onDrop={onDrop}
          onDragOver={onDragOver}
          nodesDraggable={!readOnly}
          nodesConnectable={!readOnly}
          elementsSelectable
          selectionOnDrag={false}
          selectionKeyCode="Shift"
          multiSelectionKeyCode={["Control", "Meta"]}
          panOnDrag
          deleteKeyCode={null}
          disableKeyboardA11y
          panOnScroll
          zoomOnScroll={false}
          zoomOnPinch
          zoomOnDoubleClick={false}
          minZoom={ZOOM_MIN}
          maxZoom={ZOOM_MAX}
          proOptions={{ hideAttribution: true }}
          style={{ background: "var(--fx-canvas-bg)" }}
        >
          <Background
            variant={BackgroundVariant.Dots}
            gap={22}
            size={1.4}
            color="var(--fx-canvas-dot)"
          />
          <Panel position="bottom-right" className="fx-controles" data-testid="fluxo-controles">
            <button
              type="button"
              aria-label="Aproximar"
              title="Aproximar (Ctrl + roda)"
              disabled={visao.zoom >= ZOOM_MAX}
              onClick={() => zoomRelativo(1.25)}
            >
              <ZoomIn className="size-4" aria-hidden />
            </button>
            <span className="fx-controles__zoom" data-testid="fluxo-zoom">
              {Math.round(visao.zoom * 100)}%
            </span>
            <button
              type="button"
              aria-label="Afastar"
              title="Afastar (Ctrl + roda)"
              disabled={visao.zoom <= ZOOM_MIN}
              onClick={() => zoomRelativo(0.8)}
            >
              <ZoomOut className="size-4" aria-hidden />
            </button>
            <button
              type="button"
              aria-label="Ajustar à tela"
              title={`Ajustar à tela (nunca abaixo de ${Math.round(ZOOM_LEGIVEL * 100)}%)`}
              onClick={ajustarATela}
            >
              <Maximize2 className="size-4" aria-hidden />
            </button>
            <button
              type="button"
              aria-label="Focar no passo selecionado"
              title="Focar no passo selecionado"
              disabled={!selectedNodeId}
              onClick={() => focarNo(selectedNodeId)}
            >
              <Crosshair className="size-4" aria-hidden />
            </button>
          </Panel>
          {!readOnly ? (
            <Panel position="top-left" className="fx-controles fx-controles--linha !flex-col">
              <button
                type="button"
                aria-label={
                  paletaAberta
                    ? "Esconder a biblioteca de caixas"
                    : "Mostrar a biblioteca de caixas"
                }
                aria-pressed={paletaAberta}
                data-testid="fluxo-biblioteca-alternar"
                onClick={() => setPaletaAberta((v) => !v)}
              >
                <Boxes className="size-4" aria-hidden /> Biblioteca
              </button>
              <button
                type="button"
                aria-label={
                  listaAberta ? "Esconder a lista de passos" : "Mostrar a lista de passos"
                }
                aria-pressed={listaAberta}
                data-testid="fluxo-lista-alternar"
                onClick={() => setListaAberta((v) => !v)}
              >
                <ListTree className="size-4" aria-hidden /> Lista de passos
              </button>
            </Panel>
          ) : null}
          {!cabe ? (
            <MiniMap
              pannable
              zoomable
              onClick={(_, ponto) => irPara(centralizarEm(ponto, tela, visao.zoom))}
              position="top-right"
              bgColor="var(--fx-node-bg)"
              maskColor="var(--fx-pill-bg)"
              nodeColor={(node: Node) =>
                node.type === "fluxo"
                  ? `var(${getNodeCatalog((node as FluxoFlowNode).data.node.type).style.cor})`
                  : "var(--fx-trilho-bg)"
              }
              nodeBorderRadius={10}
              style={{ width: 160, height: 96 }}
            />
          ) : null}
        </ReactFlow>
      </div>
      <AlertDialog
        open={removendo !== null}
        onOpenChange={(aberto) => {
          if (!aberto) setRemovendo(null);
        }}
      >
        <AlertDialogContent className="max-w-[calc(100vw-2rem)] sm:max-w-md">
          <AlertDialogHeader>
            <AlertDialogTitle>
              {removendo && removendo.length > 1
                ? `Remover ${removendo.length} passos?`
                : "Remover este passo?"}
            </AlertDialogTitle>
            <AlertDialogDescription>
              As ligações dele também saem. Dá para desfazer com Ctrl+Z antes de salvar.
            </AlertDialogDescription>
          </AlertDialogHeader>
          <AlertDialogFooter className="gap-2">
            <AlertDialogCancel>Cancelar</AlertDialogCancel>
            <AlertDialogAction
              className="bg-destructive text-destructive-foreground hover:bg-destructive/90"
              onClick={() => removendo && removerSelecionados(removendo)}
            >
              Remover
            </AlertDialogAction>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>
    </div>
  );
}

/** Altura do canvas: acompanha o conteúdo (sem faixa vazia enorme), dentro da altura da janela. */
function useAlturaDoCanvas(graph: FluxoGraph): number {
  const [janela, setJanela] = useState(() =>
    typeof window === "undefined" ? 900 : window.innerHeight,
  );
  useEffect(() => {
    const aoRedimensionar = () => setJanela(window.innerHeight);
    window.addEventListener("resize", aoRedimensionar);
    return () => window.removeEventListener("resize", aoRedimensionar);
  }, []);
  return useMemo(() => {
    const limites = limitesDosPassos(
      graph.nodes.map((n) => ({
        x: n.position.x,
        y: n.position.y,
        width: CAIXA_LARGURA,
        height: CAIXA_ALTURA,
      })),
    );
    return alturaIdeal(limites, { minima: 520, maxima: janela - 260 });
  }, [graph.nodes, janela]);
}

/** Canvas do Flow (React Flow). Fora da tela, nada aqui tem efeito. */
export function FluxoCanvas(props: FluxoCanvasProps) {
  const altura = useAlturaDoCanvas(props.graph);
  return (
    <TooltipProvider delayDuration={150}>
      <ReactFlowProvider>
        <div className={props.className} style={{ height: props.telaCheia ? "100%" : altura }}>
          <CanvasInterno {...props} />
        </div>
      </ReactFlowProvider>
    </TooltipProvider>
  );
}
