import { useCallback, useEffect, useMemo, useRef, useState, type ReactNode } from "react";
import { useSearchParams } from "react-router-dom";
import * as TabsPrimitive from "@radix-ui/react-tabs";
import {
  AlertTriangle,
  Bot,
  CircleHelp,
  Clock,
  Coins,
  Eye,
  History,
  LayoutGrid,
  LayoutTemplate,
  ListChecks,
  Maximize,
  Minimize,
  LogIn,
  Moon,
  Pause,
  PencilRuler,
  Play,
  Plus,
  Redo2,
  Rocket,
  Route,
  Save,
  ShoppingBag,
  Sun,
  Undo2,
  Wallet,
  Smartphone,
  Wand2,
  Workflow,
} from "lucide-react";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { Sheet, SheetContent, SheetDescription, SheetTitle } from "@/components/ui/sheet";
import { GlassCard, PageHeader, StatusBadge } from "@/components/eva/primitives";
import { ConfirmAction } from "@/components/eva/ds/ConfirmAction";
import { KpiCard } from "@/components/eva/ds/KpiCard";
import { EmptyDataState, ErrorDataState, LoadingState } from "@/components/eva/ds/States";
import { useTelaCheia } from "@/components/eva/fluxos/tela-cheia";
import { salvarAntesDeTestar } from "@/lib/eva/fluxos/teste-numero";
import { FluxoCanvas } from "@/components/eva/fluxos/FluxoCanvas";
import { FluxoEditarNatural } from "@/components/eva/fluxos/FluxoEditarNatural";
import { FluxoGaleriaModelos } from "@/components/eva/fluxos/FluxoGaleriaModelos";
import { FluxoTesteNumero, MOTIVO_SEM_DESTINO } from "@/components/eva/fluxos/FluxoTesteNumero";
import { ConteudoPassosProvider } from "@/lib/eva/fluxos/conteudo-passos";
import { FluxoListaCelular } from "@/components/eva/fluxos/FluxoListaCelular";
import { FluxoJornadaCompleta } from "@/components/eva/fluxos/FluxoJornadaCompleta";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { FluxoSidePanel, type FluxoSidePanelProps } from "@/components/eva/fluxos/FluxoSidePanel";
import {
  AtalhosDialog,
  ClientesNoNoSheet,
  NovoFluxoDialog,
  ProblemasSheet,
  SimularDialog,
  VersoesSheet,
} from "@/components/eva/fluxos/FluxoDialogs";
import {
  FluxosAgentesPadrao,
  FluxosExecucoesPadrao,
} from "@/components/eva/fluxos/FluxosAbasPadrao";
import "@/components/eva/fluxos/register";
import { SaidaAutomatica } from "@/components/eva/fluxos/SaidaAutomatica";
import { getFluxosAgentesTab, getFluxosExecucoesTab } from "@/components/eva/fluxos/slots";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { hasEvaV11Flag } from "@/lib/eva/v11/runtime";
import { PausarFlowButton } from "@/components/eva/PausarFlowButton";
import {
  FluxosDataProvider,
  useClientesNoNo,
  useFluxoContagens,
  useFluxoDetalhe,
  useFluxoMutations,
  useAlvosDeTeste,
  useFluxoModelos,
  useFluxoPainelPasso,
  useUsarModelo,
  useFluxoResultados,
  useFluxos,
  useFluxosFonte,
  useSupervisorProblemas,
} from "@/lib/eva/fluxos/hooks";
import {
  atualizarNo,
  graphsIguais,
  removerNo,
  temErro,
  validarGraph,
} from "@/lib/eva/fluxos/graph-utils";
import { calorPorNo, organizarAutomaticamente } from "@/lib/eva/fluxos/layout";
import { criarNo } from "@/lib/eva/fluxos/node-catalog";
import {
  FLUXO_KIND_LABEL,
  FLUXO_STATUS_LABEL,
  type FluxoGraph,
  type FluxoLeadFicticio,
  type FluxoModelo,
  type FluxoResumo,
  type FluxoSimulacaoPasso,
  type FluxoStatus,
  type FluxoVersao,
  type SupervisorProblema,
} from "@/lib/eva/fluxos/types";
import type { FluxosDataSource } from "@/lib/eva/fluxos/data-source";
import { cn } from "@/lib/utils";

type Aba = "agentes" | "flow" | "execucoes";
const ABAS: Aba[] = ["agentes", "flow", "execucoes"];
type Tema = "claro" | "escuro";
const CHAVE_TEMA = "eva:flow:tema";

const STATUS_TONE: Record<FluxoStatus, "neutral" | "success" | "warning"> = {
  RASCUNHO: "neutral",
  PUBLICADO: "success",
  PAUSADO: "warning",
};

const reais = (cents: number) =>
  (cents / 100).toLocaleString("pt-BR", { style: "currency", currency: "BRL" });

function useMediaQuery(query: string) {
  const [matches, setMatches] = useState(() =>
    typeof window !== "undefined" && "matchMedia" in window
      ? window.matchMedia(query).matches
      : true,
  );
  useEffect(() => {
    if (typeof window === "undefined" || !("matchMedia" in window)) return;
    const media = window.matchMedia(query);
    const onChange = () => setMatches(media.matches);
    onChange();
    media.addEventListener("change", onChange);
    return () => media.removeEventListener("change", onChange);
  }, [query]);
  return matches;
}

function useTema(): [Tema, () => void] {
  const [tema, setTema] = useState<Tema>(() => {
    try {
      return localStorage.getItem(CHAVE_TEMA) === "escuro" ? "escuro" : "claro";
    } catch {
      return "claro";
    }
  });
  const alternar = useCallback(() => {
    setTema((atual) => {
      const proximo = atual === "claro" ? "escuro" : "claro";
      try {
        localStorage.setItem(CHAVE_TEMA, proximo);
      } catch {
        /* sem armazenamento: só não lembra */
      }
      return proximo;
    });
  }, []);
  return [tema, alternar];
}

/** Histórico para desfazer e refazer (item 9). O grafo atual fica no pai; aqui só o passado e o futuro. */
function useHistorico(graph: FluxoGraph | null, setGraph: (g: FluxoGraph) => void) {
  const passado = useRef<FluxoGraph[]>([]);
  const futuro = useRef<FluxoGraph[]>([]);
  const [, forcar] = useState(0);
  const registrar = useCallback(
    (proximo: FluxoGraph) => {
      if (graph && !graphsIguais(graph, proximo)) {
        passado.current = [...passado.current.slice(-49), graph];
        futuro.current = [];
      }
      setGraph(proximo);
      forcar((n) => n + 1);
    },
    [graph, setGraph],
  );
  const limpar = useCallback(() => {
    passado.current = [];
    futuro.current = [];
    forcar((n) => n + 1);
  }, []);
  const desfazer = useCallback(() => {
    const anterior = passado.current.pop();
    if (!anterior || !graph) return;
    futuro.current.push(graph);
    setGraph(anterior);
    forcar((n) => n + 1);
  }, [graph, setGraph]);
  const refazer = useCallback(() => {
    const proximo = futuro.current.pop();
    if (!proximo || !graph) return;
    passado.current.push(graph);
    setGraph(proximo);
    forcar((n) => n + 1);
  }, [graph, setGraph]);
  return {
    registrar,
    limpar,
    desfazer,
    refazer,
    podeDesfazer: passado.current.length > 0,
    podeRefazer: futuro.current.length > 0,
  };
}

/**
 * Página "Flow e Agentes" (/fluxos). Abas: Agentes (slot da W3) | Flow (canvas) | Execuções (W1).
 * No celular o Flow é uma lista vertical só de leitura; no desktop é o editor completo.
 */
export default function FluxosV11Page({ fonte }: { fonte?: FluxosDataSource }) {
  return (
    <FluxosDataProvider fonte={fonte} origemInicial={fonte ? "exemplo" : "rpc"}>
      <FluxosPageInner />
    </FluxosDataProvider>
  );
}

function FluxosPageInner() {
  const runtime = useEvaV11Runtime();
  const empresaId = runtime.data?.empresaId ?? null;
  const { origem } = useFluxosFonte();
  const [params, setParams] = useSearchParams();
  const aba: Aba = (ABAS as string[]).includes(params.get("aba") ?? "")
    ? (params.get("aba") as Aba)
    : "flow";
  const flowId = params.get("flow");
  const problemas = useSupervisorProblemas(empresaId);
  const [problemasAbertos, setProblemasAbertos] = useState(false);
  const fluxos = useFluxos(empresaId);
  const mutations = useFluxoMutations(empresaId, flowId);

  const mudarParams = useCallback(
    (patch: Record<string, string | null>) => {
      const next = new URLSearchParams(params);
      for (const [key, value] of Object.entries(patch)) {
        if (value === null) next.delete(key);
        else next.set(key, value);
      }
      setParams(next, { replace: true });
    },
    [params, setParams],
  );

  const corrigir = async (problema: SupervisorProblema) => {
    try {
      await mutations.corrigir.mutateAsync({ problemaId: problema.id });
      toast.success(`Corrigido: ${problema.lead_ref}.`);
    } catch (error) {
      toast.error("Não deu para corrigir agora. Tente de novo.");
      console.error(error);
    }
  };

  const totalProblemas = problemas.data?.length ?? 0;
  const publicados = (fluxos.data ?? []).filter((f) => f.status === "PUBLICADO").length;

  const AgentesTab = getFluxosAgentesTab() ?? FluxosAgentesPadrao;
  const ExecucoesTab = getFluxosExecucoesTab() ?? FluxosExecucoesPadrao;

  return (
    <div className="space-y-6 pb-10">
      <PageHeader
        eyebrow="Sistema EVA"
        title="Flow e Agentes"
        description="O caminho do cliente, do primeiro contato ao pagamento e à cobrança, com os agentes que conversam em cada passo. Números ao vivo; cada passo pode ser ajustado."
        actions={
          <div className="flex flex-wrap items-center gap-2">
            <PausarFlowButton empresaId={empresaId} />
            <Button
              type="button"
              variant={totalProblemas ? "outline" : "ghost"}
              data-testid="supervisor-selo"
              className={cn(totalProblemas && "border-warning/50 text-warning hover:text-warning")}
              onClick={() => setProblemasAbertos(true)}
            >
              <AlertTriangle className="size-4" aria-hidden />
              {totalProblemas
                ? `Precisa de atenção · ${totalProblemas}`
                : "Supervisor: tudo no lugar"}
            </Button>
          </div>
        }
        meta={[
          {
            label: "Flows publicados",
            value: String(publicados),
            tone: publicados ? "success" : "neutral",
          },
          ...(origem === "exemplo"
            ? [
                {
                  label: "Dados",
                  value: "Exemplo (schema ainda não publicado)",
                  tone: "warning" as const,
                },
              ]
            : []),
        ]}
      />

      <TabsPrimitive.Root value={aba} onValueChange={(value) => mudarParams({ aba: value })}>
        <TabsPrimitive.List
          aria-label="Seções"
          className="eva-chip-surface inline-flex h-auto flex-wrap gap-2 rounded-[1.1rem] p-1.5"
        >
          {(
            [
              ["agentes", "Agentes", Bot],
              ["flow", "Flow", Workflow],
              ["execucoes", "Execuções", ListChecks],
            ] as const
          ).map(([value, label, Icon]) => (
            <TabsPrimitive.Trigger
              key={value}
              value={value}
              className="inline-flex items-center gap-2 rounded-[0.9rem] px-3 py-2 text-sm font-medium text-muted-foreground transition data-[state=active]:bg-background/86 data-[state=active]:text-foreground"
            >
              <Icon className="size-4" aria-hidden /> {label}
            </TabsPrimitive.Trigger>
          ))}
        </TabsPrimitive.List>

        <TabsPrimitive.Content value="agentes" className="mt-4 outline-none">
          <AgentesTab empresaId={empresaId} />
        </TabsPrimitive.Content>
        <TabsPrimitive.Content value="flow" className="mt-4 outline-none">
          <FlowTab
            empresaId={empresaId}
            fluxos={fluxos}
            flowId={flowId}
            problemas={problemas.data ?? []}
            onSelecionarFlow={(id) => mudarParams({ flow: id })}
            onCorrigir={corrigir}
            corrigindo={mutations.corrigir.isPending}
          />
        </TabsPrimitive.Content>
        <TabsPrimitive.Content value="execucoes" className="mt-4 outline-none">
          <ExecucoesTab empresaId={empresaId} flowId={flowId} />
        </TabsPrimitive.Content>
      </TabsPrimitive.Root>

      <ProblemasSheet
        open={problemasAbertos}
        onOpenChange={setProblemasAbertos}
        problemas={problemas.data ?? []}
        nomeDoNo={(fid, nid) =>
          nid ? `${(fluxos.data ?? []).find((f) => f.id === fid)?.name ?? "Flow"} · ${nid}` : null
        }
        onIrParaNo={(fid, nid) => {
          setProblemasAbertos(false);
          mudarParams({ aba: "flow", flow: fid, no: nid });
        }}
        onCorrigir={corrigir}
        corrigindo={mutations.corrigir.isPending}
      />
    </div>
  );
}

/* ----------------------------------------------------------------------------------- Flow */

function FlowTab({
  empresaId,
  fluxos,
  flowId,
  problemas,
  onSelecionarFlow,
  onCorrigir,
  corrigindo,
}: {
  empresaId: string | null;
  fluxos: ReturnType<typeof useFluxos>;
  flowId: string | null;
  problemas: SupervisorProblema[];
  onSelecionarFlow: (id: string | null) => void;
  onCorrigir: (problema: SupervisorProblema) => void;
  corrigindo: boolean;
}) {
  const isDesktop = useMediaQuery("(min-width: 1024px)");
  const readOnly = !isDesktop;
  const [tema, alternarTema] = useTema();
  const [params, setParams] = useSearchParams();
  // Modo criação (?modo=criacao): só nele aparecem as ferramentas de editar, salvar e publicar.
  const modoCriacao = params.get("modo") === "criacao";
  const podeEditar = !readOnly && modoCriacao;
  // Jornada completa (?visao=completo): os Flows de sistema em sequência, só leitura.
  const visaoCompleta = params.get("visao") === "completo";
  const trocarParam = useCallback(
    (chave: "modo" | "visao", valor: string | null) => {
      const next = new URLSearchParams(params);
      if (valor) next.set(chave, valor);
      else next.delete(chave);
      setParams(next, { replace: true });
    },
    [params, setParams],
  );
  const lista = fluxos.data ?? [];
  const flowAtivoId =
    flowId && lista.some((f) => f.id === flowId) ? flowId : (lista[0]?.id ?? null);
  const flow = lista.find((f) => f.id === flowAtivoId) ?? null;

  useEffect(() => {
    if (flowAtivoId && flowAtivoId !== flowId) onSelecionarFlow(flowAtivoId);
  }, [flowAtivoId, flowId, onSelecionarFlow]);

  const detalhe = useFluxoDetalhe(flowAtivoId);
  const resultados = useFluxoResultados(flowAtivoId);
  const runtimeFlags = useEvaV11Runtime();
  const painelLigado = hasEvaV11Flag(runtimeFlags.data, "eva.flow_painel_passo");
  const naturalLigado = hasEvaV11Flag(runtimeFlags.data, "eva.flow_editar_natural");
  const [naturalAberto, setNaturalAberto] = useState(false);
  const testeLigado = hasEvaV11Flag(runtimeFlags.data, "eva.flow_teste_numero");
  const [testeAberto, setTesteAberto] = useState(false);
  const alvosDeTeste = useAlvosDeTeste(empresaId, testeLigado);
  const semDestinoDeTeste = (alvosDeTeste.data?.destinos ?? 0) === 0;
  const galeriaLigada = hasEvaV11Flag(runtimeFlags.data, "eva.flow_galeria_modelos");
  const [galeriaAberta, setGaleriaAberta] = useState(false);
  const modelos = useFluxoModelos(empresaId, galeriaLigada && galeriaAberta);
  const usarModelo = useUsarModelo(empresaId);
  const [usandoModelo, setUsandoModelo] = useState<string | null>(null);
  const copiarModelo = async (modelo: FluxoModelo) => {
    setUsandoModelo(modelo.key);
    try {
      const novo = await usarModelo.mutateAsync(modelo.key);
      setGaleriaAberta(false);
      onSelecionarFlow(novo.id);
      toast.success(`Modelo "${modelo.nome}" copiado como rascunho.`);
    } catch (error) {
      toast.error("Não deu para copiar o modelo agora.");
      console.error(error);
    } finally {
      setUsandoModelo(null);
    }
  };
  const painel = useFluxoPainelPasso(flowAtivoId, painelLigado);
  const mutations = useFluxoMutations(empresaId, flowAtivoId);

  const [graph, setGraph] = useState<FluxoGraph | null>(null);
  const [graphBase, setGraphBase] = useState<FluxoGraph | null>(null);
  const [versaoAberta, setVersaoAberta] = useState<FluxoVersao | null>(null);
  const [selectedNodeId, setSelectedNodeId] = useState<string | null>(null);
  const [destacados, setDestacados] = useState<ReadonlySet<string>>(new Set());
  const [noAtivo, setNoAtivo] = useState<string | null>(null);
  const [passos, setPassos] = useState<FluxoSimulacaoPasso[] | null>(null);
  const [novoAberto, setNovoAberto] = useState(false);
  const [simularAberto, setSimularAberto] = useState(false);
  const [versoesAberto, setVersoesAberto] = useState(false);
  const [atalhosAberto, setAtalhosAberto] = useState(false);
  const [clientesDoNo, setClientesDoNo] = useState<string | null>(null);
  const [editorAberto, setEditorAberto] = useState(false);
  const [reencaixar, setReencaixar] = useState(0);
  const telaCheia = useTelaCheia();
  const cheia = telaCheia.cheia && !readOnly;
  const historico = useHistorico(graph, setGraph);
  const clientes = useClientesNoNo(flowAtivoId, clientesDoNo);

  // Versão que a tela quer manter aberta (a que acabou de salvar ou a escolhida em Versões).
  const versaoDesejada = useRef<{ flowId: string | null; versionId: string | null }>({
    flowId: null,
    versionId: null,
  });

  // Abre a versão desejada, senão a publicada, senão a mais recente, quando o detalhe chega ou o
  // Flow muda. Um refetch do mesmo Flow com a mesma versão aberta não apaga o que está sendo editado.
  useEffect(() => {
    const data = detalhe.data;
    if (!data) return;
    const mesmoFlow = versaoDesejada.current.flowId === data.flow.id;
    const versao =
      (mesmoFlow
        ? data.versions.find((v) => v.id === versaoDesejada.current.versionId)
        : undefined) ??
      data.versions.find((v) => v.id === data.flow.current_version_id) ??
      data.versions[0] ??
      null;
    if (mesmoFlow && graph && versao?.id === versaoAberta?.id) return;
    versaoDesejada.current = { flowId: data.flow.id, versionId: versao?.id ?? null };
    const base: FluxoGraph = versao?.graph ?? {
      nodes: [criarNo("gatilho", { x: 80, y: 120 }, { id: "gatilho", label: "Começa aqui" })],
      edges: [],
    };
    setVersaoAberta(versao);
    setGraph(base);
    setGraphBase(base);
    historico.limpar();
    setDestacados(new Set());
    setNoAtivo(null);
    setPassos(null);
    const noPedido = params.get("no");
    setSelectedNodeId(noPedido && base.nodes.some((n) => n.id === noPedido) ? noPedido : null);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [detalhe.data]);

  const contagens = useFluxoContagens(flowAtivoId, graphBase);
  const dirty = Boolean(graph && graphBase && !graphsIguais(graph, graphBase));
  const problemasValidacao = useMemo(() => (graph ? validarGraph(graph) : []), [graph]);
  const bloqueado = temErro(problemasValidacao);
  const errosPorNo = useMemo(() => {
    const mapa: Record<string, string> = {};
    for (const p of problemasValidacao)
      if (p.nodeId && !mapa[p.nodeId]) mapa[p.nodeId] = p.mensagem;
    return mapa;
  }, [problemasValidacao]);
  const calor = useMemo(
    () => (graph && contagens.data ? calorPorNo(graph, contagens.data.nodes) : {}),
    [graph, contagens.data],
  );

  const problemasDoFlow = useMemo(
    () => problemas.filter((p) => p.flow_id === flowAtivoId),
    [problemas, flowAtivoId],
  );
  const problemasPorNo = useMemo(() => {
    const mapa: Record<string, number> = {};
    for (const p of problemasDoFlow) if (p.node_id) mapa[p.node_id] = (mapa[p.node_id] ?? 0) + 1;
    return mapa;
  }, [problemasDoFlow]);

  const selectedNode = graph?.nodes.find((n) => n.id === selectedNodeId) ?? null;

  const selecionarNo = useCallback(
    (id: string | null) => {
      setSelectedNodeId(id);
      if (params.get("no")) {
        const next = new URLSearchParams(params);
        next.delete("no");
        setParams(next, { replace: true });
      }
    },
    [params, setParams],
  );

  const propsDoPainel = {
    node: selectedNode,
    flow,
    readOnly: !podeEditar,
    leads: selectedNode ? (contagens.data?.nodes[selectedNode.id]?.leads ?? null) : null,
    erro: selectedNode ? (errosPorNo[selectedNode.id] ?? null) : null,
    problemas: problemasDoFlow.filter((p) => p.node_id === selectedNodeId),
    onChange: (patch: Parameters<FluxoSidePanelProps["onChange"]>[0]) => {
      if (graph && selectedNodeId)
        historico.registrar(atualizarNo(graph, selectedNodeId, patch as never));
    },
    onRemove: () => {
      if (graph && selectedNodeId) historico.registrar(removerNo(graph, selectedNodeId));
      selecionarNo(null);
    },
    onClose: () => selecionarNo(null),
    onAbrirClientes: setClientesDoNo,
    onCorrigir,
    corrigindo,
  };

  const salvar = async () => {
    if (!graph) return null;
    try {
      const versao = await mutations.salvarRascunho.mutateAsync({ graph, note: null });
      versaoDesejada.current = { flowId: flowAtivoId, versionId: versao.id };
      setVersaoAberta(versao);
      setGraphBase(versao.graph);
      setGraph(versao.graph);
      toast.success(`Rascunho salvo como versão ${versao.version}.`);
      return versao;
    } catch (error) {
      toast.error("Não deu para salvar o rascunho agora. Tente de novo.");
      console.error(error);
      return null;
    }
  };

  const publicar = async (versao?: FluxoVersao) => {
    let alvo = versao ?? versaoAberta;
    if (!versao && dirty) alvo = await salvar();
    if (!alvo) return;
    try {
      await mutations.publicar.mutateAsync({ versionId: alvo.id });
      toast.success(`Versão ${alvo.version} publicada.`);
      setVersoesAberto(false);
    } catch (error) {
      toast.error("Não deu para publicar agora. Tente de novo.");
      console.error(error);
    }
  };

  // O teste roda o Flow SALVO: com mudança não salva, salva o rascunho antes de abrir o teste.
  const abrirTeste = async () => {
    if (await salvarAntesDeTestar({ alterado: dirty, salvar })) setTesteAberto(true);
  };

  const pausar = async () => {
    try {
      await mutations.pausar.mutateAsync();
      toast.success("Flow pausado. Ninguém novo entra até publicar de novo.");
    } catch (error) {
      toast.error("Não deu para pausar agora.");
      console.error(error);
    }
  };

  const simular = async (lead: FluxoLeadFicticio) => {
    if (!graph) return;
    try {
      const resultado = await mutations.simular.mutateAsync({
        versionId: dirty ? null : (versaoAberta?.id ?? null),
        graph,
        lead,
      });
      setPassos(resultado);
      setDestacados(new Set(resultado.map((p) => p.node_id)));
    } catch (error) {
      toast.error("A simulação não rodou agora.");
      console.error(error);
    }
  };

  const criar = async (name: string, productKey: string | null) => {
    try {
      const novo = await mutations.criar.mutateAsync({ name, productKey });
      setNovoAberto(false);
      onSelecionarFlow(novo.id);
      toast.success(`Flow "${novo.name}" criado como rascunho.`);
    } catch (error) {
      toast.error("Não deu para criar o Flow agora.");
      console.error(error);
    }
  };

  const organizar = () => {
    if (!graph) return;
    historico.registrar(organizarAutomaticamente(graph));
    setReencaixar((v) => v + 1);
    toast.success("Caixas organizadas em linhas, na ordem do Flow.");
  };

  if (fluxos.isLoading) return <LoadingState rows={3} />;
  if (fluxos.isError) return <ErrorDataState onRetry={() => void fluxos.refetch()} />;
  if (lista.length === 0) {
    return (
      <>
        <EmptyDataState
          title="Nenhum Flow ainda"
          description="Crie o primeiro Flow e desenhe o caminho do cliente, passo a passo."
          action={
            !readOnly ? (
              <Button onClick={() => setNovoAberto(true)}>
                <Plus className="size-4" /> Novo Flow
              </Button>
            ) : undefined
          }
        />
        <NovoFluxoDialog
          open={novoAberto}
          onOpenChange={setNovoAberto}
          onCriar={criar}
          pendente={mutations.criar.isPending}
        />
      </>
    );
  }

  const res = resultados.data;

  const abrirDaJornada = (id: string) => {
    const next = new URLSearchParams(params);
    next.set("flow", id);
    next.delete("visao");
    setParams(next, { replace: true });
  };

  const botoesDeVisao = (
    <>
      <Button
        variant={visaoCompleta ? "secondary" : "outline"}
        size="sm"
        aria-pressed={visaoCompleta}
        data-testid="fluxo-jornada-alternar"
        onClick={() => trocarParam("visao", visaoCompleta ? null : "completo")}
        title="Ver entrada, venda, cobrança e pós-venda em sequência"
      >
        <Route className="size-4" /> {visaoCompleta ? "Ver um Flow" : "Fluxo completo"}
      </Button>
      {readOnly ? null : (
        <Button
          variant={modoCriacao ? "secondary" : "default"}
          size="sm"
          aria-pressed={modoCriacao}
          data-testid="fluxo-modo-criacao"
          disabled={modoCriacao && dirty}
          onClick={() => {
            const next = new URLSearchParams(params);
            if (modoCriacao) next.delete("modo");
            else {
              next.set("modo", "criacao");
              next.delete("visao");
            }
            setParams(next, { replace: true });
          }}
          title={
            modoCriacao && dirty
              ? "Salve o rascunho antes de sair do modo criação"
              : modoCriacao
                ? "Voltar a só visualizar"
                : "Mostrar as ferramentas para criar e editar"
          }
        >
          {modoCriacao ? <Eye className="size-4" /> : <PencilRuler className="size-4" />}{" "}
          {modoCriacao ? "Sair do modo criação" : "Modo criação"}
        </Button>
      )}
    </>
  );

  if (visaoCompleta) {
    return (
      <div className="space-y-4">
        <ListaDeFlows
          lista={lista}
          ativo={null}
          problemas={problemas}
          onSelecionar={abrirDaJornada}
          acoes={botoesDeVisao}
        />
        <FluxoJornadaCompleta lista={lista} tema={tema} onAbrirFluxo={abrirDaJornada} />
      </div>
    );
  }

  return (
    <div className="space-y-4">
      {cheia ? null : (
        <ListaDeFlows
          lista={lista}
          ativo={flowAtivoId}
          problemas={problemas}
          onSelecionar={onSelecionarFlow}
          onNovo={podeEditar ? () => setNovoAberto(true) : undefined}
          onGaleria={podeEditar && galeriaLigada ? () => setGaleriaAberta(true) : undefined}
          acoes={botoesDeVisao}
        />
      )}

      {res && !cheia ? (
        <section
          aria-label="Resultados do Flow"
          data-testid="fluxo-resultados"
          className="grid gap-3 grid-cols-2 md:grid-cols-3 xl:grid-cols-5"
        >
          <KpiCard
            label="Entradas"
            value={res.entradas}
            helper={`Últimos ${res.periodo_dias} dias`}
            icon={LogIn}
            tone="info"
          />
          <KpiCard
            label="Vendas"
            value={res.vendas}
            helper={
              res.entradas
                ? `${Math.round((res.vendas / res.entradas) * 100)}% das entradas`
                : "Sem entradas"
            }
            icon={ShoppingBag}
            tone={res.vendas ? "success" : "neutral"}
          />
          <KpiCard
            label="Receita"
            value={reais(res.receita_cents)}
            helper="Pagamentos confirmados"
            icon={Wallet}
            tone="success"
          />
          <KpiCard
            label="Custo de IA"
            value={reais(res.custo_ia_cents)}
            helper="Conversas dos agentes"
            icon={Coins}
            tone="neutral"
          />
          <KpiCard
            label="Tempo até a venda"
            value={res.tempo_medio_venda_horas === null ? "–" : `${res.tempo_medio_venda_horas}h`}
            helper="Média do gatilho ao pagamento"
            icon={Clock}
            tone="neutral"
          />
        </section>
      ) : null}

      <div data-testid="fluxo-editor" data-tela-cheia={cheia}>
        <GlassCard
          className={cn(
            "overflow-hidden",
            cheia && "fixed inset-0 z-[45] flex flex-col rounded-none border-0 bg-background",
          )}
        >
          <header className="flex flex-col gap-3 border-b border-border/50 p-4 lg:flex-row lg:items-center lg:justify-between">
            <div className="flex min-w-0 flex-wrap items-center gap-2">
              <h2 className="sr-only">{flow?.name ?? "Flow"}</h2>
              <Select
                value={flowAtivoId ?? undefined}
                onValueChange={(id) => onSelecionarFlow(id)}
                disabled={dirty}
              >
                <SelectTrigger
                  className="h-9 w-auto min-w-[12rem] max-w-[22rem] text-base font-semibold"
                  aria-label="Escolher o Flow"
                  data-testid="fluxo-seletor"
                  title={dirty ? "Salve o rascunho antes de trocar de Flow" : "Escolher o Flow"}
                >
                  <SelectValue placeholder="Escolha um Flow" />
                </SelectTrigger>
                <SelectContent>
                  {lista.map((f) => (
                    <SelectItem key={f.id} value={f.id}>
                      {f.name}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
              {flow ? (
                <StatusBadge tone={STATUS_TONE[flow.status]}>
                  {FLUXO_STATUS_LABEL[flow.status]}
                </StatusBadge>
              ) : null}
              {flow ? (
                <StatusBadge tone="neutral">{FLUXO_KIND_LABEL[flow.kind]}</StatusBadge>
              ) : null}
              {versaoAberta ? (
                <StatusBadge tone="neutral">v{versaoAberta.version}</StatusBadge>
              ) : null}
              {dirty ? (
                <StatusBadge tone="warning" className="whitespace-nowrap">
                  Alterações não salvas
                </StatusBadge>
              ) : null}
              {bloqueado ? (
                <StatusBadge tone="danger" className="whitespace-nowrap">
                  {problemasValidacao.filter((p) => p.nivel === "erro")[0]?.mensagem}
                </StatusBadge>
              ) : null}
            </div>
            {readOnly ? (
              <div className="flex items-center gap-2">
                <p data-testid="fluxo-aviso-celular" className="text-xs text-muted-foreground">
                  No celular você só visualiza. Para editar, abra no computador.
                </p>
                <Button
                  variant="ghost"
                  size="icon"
                  aria-label="Alternar claro e escuro"
                  onClick={alternarTema}
                >
                  {tema === "claro" ? <Moon className="size-4" /> : <Sun className="size-4" />}
                </Button>
              </div>
            ) : (
              <div className="flex flex-wrap items-center gap-2" data-testid="fluxo-acoes">
                {podeEditar ? (
                  <>
                    <Button
                      variant="ghost"
                      size="icon"
                      aria-label="Desfazer"
                      title="Desfazer (Ctrl+Z)"
                      disabled={!historico.podeDesfazer}
                      onClick={historico.desfazer}
                    >
                      <Undo2 className="size-4" />
                    </Button>
                    <Button
                      variant="ghost"
                      size="icon"
                      aria-label="Refazer"
                      title="Refazer (Ctrl+Y)"
                      disabled={!historico.podeRefazer}
                      onClick={historico.refazer}
                    >
                      <Redo2 className="size-4" />
                    </Button>
                    <Button
                      variant="ghost"
                      size="sm"
                      onClick={organizar}
                      disabled={!graph}
                      title="Organizar automaticamente"
                    >
                      <LayoutGrid className="size-4" /> Organizar
                    </Button>
                  </>
                ) : null}
                {podeEditar && naturalLigado ? (
                  <Button
                    variant="ghost"
                    size="sm"
                    onClick={() => setNaturalAberto(true)}
                    disabled={!graph}
                    data-testid="fluxo-editar-falando"
                    title="Diga o que quer mudar e veja o antes e o depois"
                  >
                    <Wand2 className="size-4" /> Editar falando
                  </Button>
                ) : null}
                <Button
                  variant={cheia ? "secondary" : "ghost"}
                  size="sm"
                  onClick={telaCheia.alternar}
                  aria-pressed={cheia}
                  data-testid="fluxo-tela-cheia"
                  title={cheia ? "Sair da tela cheia (Esc)" : "Ver o Flow em tela cheia"}
                >
                  {cheia ? <Minimize className="size-4" /> : <Maximize className="size-4" />}{" "}
                  {cheia ? "Sair da tela cheia" : "Tela cheia"}
                </Button>
                <Button
                  variant="ghost"
                  size="icon"
                  aria-label="Alternar claro e escuro"
                  title="Claro ou escuro"
                  onClick={alternarTema}
                >
                  {tema === "claro" ? <Moon className="size-4" /> : <Sun className="size-4" />}
                </Button>
                <Button
                  variant="ghost"
                  size="icon"
                  aria-label="Atalhos"
                  title="Atalhos e dicas"
                  onClick={() => setAtalhosAberto(true)}
                >
                  <CircleHelp className="size-4" />
                </Button>
                <span className="mx-1 hidden h-5 w-px bg-border lg:block" aria-hidden />
                <Button
                  variant="outline"
                  size="sm"
                  onClick={() => setSimularAberto(true)}
                  disabled={!graph}
                >
                  <Play className="size-4" /> Simular
                </Button>
                {testeLigado ? (
                  <>
                    <Button
                      variant="outline"
                      size="sm"
                      data-testid="fluxo-testar-whatsapp"
                      onClick={() => void abrirTeste()}
                      disabled={!graph || semDestinoDeTeste || mutations.salvarRascunho.isPending}
                      title={
                        semDestinoDeTeste
                          ? MOTIVO_SEM_DESTINO
                          : dirty
                            ? "Salva o rascunho e testa no meu WhatsApp"
                            : "Testar no meu WhatsApp"
                      }
                    >
                      <Smartphone className="size-4" /> Testar no meu WhatsApp
                    </Button>
                    {semDestinoDeTeste && !alvosDeTeste.isLoading ? (
                      <span
                        data-testid="fluxo-testar-motivo"
                        className="max-w-[16rem] text-[0.7rem] leading-tight text-muted-foreground"
                      >
                        {MOTIVO_SEM_DESTINO}
                      </span>
                    ) : null}
                  </>
                ) : null}
                {podeEditar ? (
                  <>
                    <Button
                      variant="outline"
                      size="sm"
                      onClick={() => void salvar()}
                      disabled={!dirty || mutations.salvarRascunho.isPending}
                    >
                      <Save className="size-4" /> Salvar rascunho
                    </Button>
                    <ConfirmAction
                      trigger={
                        <Button
                          size="sm"
                          disabled={bloqueado || !graph || mutations.publicar.isPending}
                        >
                          <Rocket className="size-4" /> Publicar
                        </Button>
                      }
                      title="Publicar este Flow?"
                      description={
                        dirty
                          ? "As alterações serão salvas como uma nova versão e publicadas. Mensagens, cobranças e ligações só acontecem com a execução de Flows ligada pela Diretoria."
                          : "A versão aberta passa a valer para quem entrar agora. Mensagens, cobranças e ligações só acontecem com a execução de Flows ligada pela Diretoria."
                      }
                      confirmLabel="Publicar"
                      onConfirm={() => void publicar()}
                    />
                  </>
                ) : null}
                <Button variant="ghost" size="sm" onClick={() => setVersoesAberto(true)}>
                  <History className="size-4" /> Versões
                </Button>
                {flow?.status === "PUBLICADO" ? (
                  <Button
                    variant="ghost"
                    size="sm"
                    onClick={() => void pausar()}
                    disabled={mutations.pausar.isPending}
                  >
                    <Pause className="size-4" /> Pausar
                  </Button>
                ) : null}
              </div>
            )}
          </header>

          {detalhe.isLoading || !graph ? (
            <div className="p-5">
              <LoadingState rows={2} />
            </div>
          ) : detalhe.isError ? (
            <div className="p-5">
              <ErrorDataState onRetry={() => void detalhe.refetch()} />
            </div>
          ) : (
            <>
              {podeEditar && flow?.kind === "CUSTOM" ? (
                <SaidaAutomatica graph={graph} onChange={historico.registrar} />
              ) : null}
              <ConteudoPassosProvider empresaId={empresaId} graph={graph}>
                <div
                  className={cn(
                    "grid gap-0",
                    cheia
                      ? "relative min-h-0 flex-1 grid-cols-1 grid-rows-[minmax(0,1fr)]"
                      : "lg:grid-cols-[minmax(0,1fr)_22rem]",
                  )}
                >
                  {readOnly ? (
                    <FluxoListaCelular
                      graph={graph}
                      contagens={contagens.data ?? null}
                      problemasPorNo={problemasPorNo}
                      selectedNodeId={selectedNodeId}
                      onSelectNode={selecionarNo}
                      tema={tema}
                    />
                  ) : (
                    <FluxoCanvas
                      flowKey={`${flowAtivoId}:${versaoAberta?.id ?? "nova"}`}
                      graph={graph}
                      contagens={contagens.data ?? null}
                      problemasPorNo={problemasPorNo}
                      errosPorNo={errosPorNo}
                      calorPorNo={calor}
                      destacados={destacados}
                      noAtivo={noAtivo}
                      tema={tema}
                      readOnly={!podeEditar}
                      selectedNodeId={selectedNodeId}
                      onSelectNode={selecionarNo}
                      onGraphChange={historico.registrar}
                      onAbrirClientes={setClientesDoNo}
                      onAbrirEditor={(id) => {
                        selecionarNo(id);
                        setEditorAberto(true);
                      }}
                      reencaixarKey={reencaixar}
                      painelPorNo={painelLigado ? painel.data : undefined}
                      onDesfazer={podeEditar ? historico.desfazer : undefined}
                      onRefazer={podeEditar ? historico.refazer : undefined}
                      telaCheia={cheia}
                    />
                  )}
                  {cheia ? (
                    selectedNode && !editorAberto ? (
                      <FluxoSidePanel
                        {...propsDoPainel}
                        node={selectedNode}
                        onClose={() => selecionarNo(null)}
                        className="absolute inset-y-0 right-0 z-10 w-[22rem] max-w-full overflow-y-auto rounded-none border-l border-border/50 shadow-xl"
                      />
                    ) : null
                  ) : (
                    <FluxoSidePanel
                      {...propsDoPainel}
                      node={editorAberto ? null : selectedNode}
                      onClose={() => selecionarNo(null)}
                      className="m-3 max-h-[70vh] lg:m-0 lg:max-h-none lg:rounded-none lg:border-l lg:border-border/50"
                    />
                  )}
                </div>
              </ConteudoPassosProvider>
            </>
          )}
        </GlassCard>
      </div>

      {!readOnly ? (
        <Sheet open={editorAberto && Boolean(selectedNode)} onOpenChange={setEditorAberto}>
          <SheetContent
            side="right"
            data-testid="fluxo-editor-completo"
            className="w-full gap-0 p-0 sm:max-w-3xl [&>button.absolute]:hidden"
          >
            <SheetTitle className="sr-only">Editor do passo</SheetTitle>
            <SheetDescription className="sr-only">
              Edição completa do passo selecionado.
            </SheetDescription>
            <FluxoSidePanel
              {...propsDoPainel}
              onClose={() => setEditorAberto(false)}
              onRemove={() => {
                propsDoPainel.onRemove();
                setEditorAberto(false);
              }}
              className="h-full rounded-none border-0"
            />
          </SheetContent>
        </Sheet>
      ) : null}

      {problemasValidacao.length && !cheia ? (
        <ul data-testid="fluxo-avisos" className="flex flex-wrap gap-2 text-xs">
          {problemasValidacao.slice(0, 4).map((p, index) => (
            <li
              key={`${p.nodeId ?? "fluxo"}-${index}`}
              className={cn(
                "rounded-full px-3 py-1",
                p.nivel === "erro" ? "eva-tone-danger" : "eva-tone-warning",
              )}
            >
              {p.mensagem}
            </li>
          ))}
        </ul>
      ) : null}

      {testeLigado && graph && empresaId && flowAtivoId ? (
        <FluxoTesteNumero
          open={testeAberto}
          onOpenChange={setTesteAberto}
          empresaId={empresaId}
          flowId={flowAtivoId}
          graph={graph}
        />
      ) : null}
      {galeriaLigada ? (
        <FluxoGaleriaModelos
          open={galeriaAberta}
          onOpenChange={setGaleriaAberta}
          modelos={modelos.data ?? []}
          carregando={modelos.isLoading}
          erro={modelos.isError}
          usando={usandoModelo}
          onUsar={(m) => void copiarModelo(m)}
        />
      ) : null}
      {naturalLigado && graph && empresaId && flowAtivoId ? (
        <FluxoEditarNatural
          open={naturalAberto}
          onOpenChange={setNaturalAberto}
          empresaId={empresaId}
          flowId={flowAtivoId}
          graph={graph}
          onAplicar={(novo) => {
            historico.registrar(novo);
            setReencaixar((v) => v + 1);
            toast.success("Mudança aplicada no rascunho. Revise e salve quando quiser.");
          }}
        />
      ) : null}
      <NovoFluxoDialog
        open={novoAberto}
        onOpenChange={setNovoAberto}
        onCriar={criar}
        pendente={mutations.criar.isPending}
      />
      <SimularDialog
        open={simularAberto}
        onOpenChange={(open) => {
          setSimularAberto(open);
          if (!open) {
            setPassos(null);
            setNoAtivo(null);
          }
        }}
        onSimular={simular}
        passos={passos}
        pendente={mutations.simular.isPending}
        onPassoAtivo={setNoAtivo}
      />
      <VersoesSheet
        open={versoesAberto}
        onOpenChange={setVersoesAberto}
        versoes={detalhe.data?.versions ?? []}
        versaoAtualId={flow?.current_version_id ?? null}
        versaoAbertaId={versaoAberta?.id ?? null}
        readOnly={readOnly}
        onAbrir={(versao) => {
          versaoDesejada.current = { flowId: flowAtivoId, versionId: versao.id };
          setVersaoAberta(versao);
          setGraph(versao.graph);
          setGraphBase(versao.graph);
          historico.limpar();
          setDestacados(new Set());
          selecionarNo(null);
          setVersoesAberto(false);
        }}
        onPublicar={(versao) => void publicar(versao)}
        pendente={mutations.publicar.isPending}
      />
      <AtalhosDialog open={atalhosAberto} onOpenChange={setAtalhosAberto} />
      <ClientesNoNoSheet
        open={Boolean(clientesDoNo)}
        onOpenChange={(open) => !open && setClientesDoNo(null)}
        titulo={graph?.nodes.find((n) => n.id === clientesDoNo)?.label ?? ""}
        clientes={clientes.data ?? []}
        carregando={clientes.isLoading}
      />
    </div>
  );
}

function ListaDeFlows({
  lista,
  ativo,
  problemas,
  onSelecionar,
  onNovo,
  onGaleria,
  acoes,
}: {
  lista: FluxoResumo[];
  ativo: string | null;
  problemas: SupervisorProblema[];
  onSelecionar: (id: string) => void;
  onNovo?: () => void;
  onGaleria?: () => void;
  /** Botões de visão (fluxo completo e modo criação), à direita da lista. */
  acoes?: ReactNode;
}) {
  return (
    <div className="flex flex-wrap items-center gap-2">
      <div
        className="flex min-w-0 flex-1 items-center gap-2 overflow-x-auto pb-1"
        data-testid="fluxo-lista"
      >
        {lista.map((f) => {
          const alertas = problemas.filter((p) => p.flow_id === f.id).length;
          const selecionado = f.id === ativo;
          return (
            <button
              key={f.id}
              type="button"
              data-testid="fluxo-cartao"
              aria-pressed={selecionado}
              onClick={() => onSelecionar(f.id)}
              className={cn(
                "eva-chip-surface flex shrink-0 items-center gap-2 rounded-2xl px-3.5 py-2 text-left text-sm transition",
                selecionado
                  ? "bg-background/86 text-foreground ring-1 ring-primary/50"
                  : "text-muted-foreground hover:text-foreground",
              )}
            >
              <span
                className={cn(
                  "size-2 rounded-full",
                  f.status === "PUBLICADO"
                    ? "bg-success"
                    : f.status === "PAUSADO"
                      ? "bg-warning"
                      : "bg-muted-foreground/60",
                )}
                aria-hidden
              />
              <span className="font-medium">{f.name}</span>
              {alertas ? (
                <span className="eva-tone-warning rounded-full px-1.5 text-[0.65rem] font-semibold">
                  {alertas}
                </span>
              ) : null}
            </button>
          );
        })}
        {onNovo ? (
          <Button variant="outline" size="sm" className="shrink-0 rounded-2xl" onClick={onNovo}>
            <Plus className="size-4" /> Novo Flow
          </Button>
        ) : null}
        {onGaleria ? (
          <Button
            variant="ghost"
            size="sm"
            className="shrink-0 rounded-2xl"
            onClick={onGaleria}
            data-testid="fluxo-galeria-abrir"
          >
            <LayoutTemplate className="size-4" /> Galeria de modelos
          </Button>
        ) : null}
      </div>
      {acoes ? <div className="flex shrink-0 items-center gap-2">{acoes}</div> : null}
    </div>
  );
}
