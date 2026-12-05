import { createContext, useContext, useMemo, useState, type ReactNode } from "react";
import { useMutation, useQueries, useQuery, useQueryClient } from "@tanstack/react-query";
import { rawRpc } from "@/integrations/supabase/rpc";
import {
  createExemploFluxosDataSource,
  createFluxosDataSourceComRecuo,
  createRpcFluxosDataSource,
  type FluxosDataSource,
  type FluxosOrigem,
} from "./data-source";
import { carregarAlvosDeTeste } from "./teste-numero";
import type { FluxoGraph, FluxoLeadFicticio } from "./types";

type FluxosContextValue = {
  fonte: FluxosDataSource;
  origem: FluxosOrigem;
};

const FluxosContext = createContext<FluxosContextValue | null>(null);

/**
 * Fornece a fonte de dados à tela. Por padrão: RPCs do contrato com recuo para dados de exemplo.
 * Testes passam `fonte` direto.
 */
export function FluxosDataProvider({
  children,
  fonte,
  origemInicial = "rpc",
}: {
  children: ReactNode;
  fonte?: FluxosDataSource;
  origemInicial?: FluxosOrigem;
}) {
  const [origem, setOrigem] = useState<FluxosOrigem>(fonte ? origemInicial : "rpc");
  const value = useMemo<FluxosContextValue>(() => {
    if (fonte) return { fonte, origem };
    return {
      fonte: createFluxosDataSourceComRecuo(
        createRpcFluxosDataSource(rawRpc),
        createExemploFluxosDataSource(),
        setOrigem,
      ),
      origem,
    };
  }, [fonte, origem]);
  return <FluxosContext.Provider value={value}>{children}</FluxosContext.Provider>;
}

export function useFluxosFonte() {
  const ctx = useContext(FluxosContext);
  if (!ctx) throw new Error("useFluxosFonte precisa de FluxosDataProvider");
  return ctx;
}

const chave = {
  lista: (empresaId: string | null) => ["eva-fluxos", "lista", empresaId] as const,
  detalhe: (flowId: string | null) => ["eva-fluxos", "detalhe", flowId] as const,
  contagens: (flowId: string | null) => ["eva-fluxos", "contagens", flowId] as const,
  execucoes: (empresaId: string | null, flowId: string | null) =>
    ["eva-fluxos", "execucoes", empresaId, flowId] as const,
  problemas: (empresaId: string | null) => ["eva-fluxos", "problemas", empresaId] as const,
  resultados: (flowId: string | null) => ["eva-fluxos", "resultados", flowId] as const,
  painel: (flowId: string | null) => ["eva-fluxos", "painel-passo", flowId] as const,
  modelos: (empresaId: string | null) => ["eva-fluxos", "modelos", empresaId] as const,
  clientesNoNo: (flowId: string | null, nodeId: string | null) =>
    ["eva-fluxos", "clientes-no-no", flowId, nodeId] as const,
};

export function useFluxoResultados(flowId: string | null) {
  const { fonte } = useFluxosFonte();
  return useQuery({
    queryKey: chave.resultados(flowId),
    enabled: Boolean(flowId),
    queryFn: () => fonte.resultadosDoFlow(flowId!),
    refetchInterval: 60_000,
    retry: false,
  });
}

export function useFluxoPainelPasso(flowId: string | null, ligado: boolean) {
  const { fonte } = useFluxosFonte();
  return useQuery({
    queryKey: chave.painel(flowId),
    enabled: Boolean(flowId) && ligado,
    queryFn: () => fonte.painelPorPasso(flowId!),
    refetchInterval: 60_000,
    retry: false,
  });
}

export function useFluxoModelos(empresaId: string | null, ligado: boolean) {
  const { fonte } = useFluxosFonte();
  return useQuery({
    queryKey: chave.modelos(empresaId),
    enabled: Boolean(empresaId) && ligado,
    queryFn: () => fonte.listarModelos(empresaId!),
    staleTime: 5 * 60_000,
    retry: false,
  });
}

export function useUsarModelo(empresaId: string | null) {
  const { fonte } = useFluxosFonte();
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: (key: string) => fonte.usarModelo(empresaId!, key),
    onSuccess: () => void queryClient.invalidateQueries({ queryKey: chave.lista(empresaId) }),
  });
}

/** Destinos de teste que valem agora (flag eva.flow_teste_numero); sem nenhum, o botão fica desligado. */
export function useAlvosDeTeste(empresaId: string | null, ligado: boolean) {
  return useQuery({
    queryKey: ["eva-fluxos", "alvos-de-teste", empresaId] as const,
    enabled: Boolean(empresaId) && ligado,
    queryFn: () => carregarAlvosDeTeste(empresaId!),
    staleTime: 60_000,
    retry: false,
  });
}

export function useClientesNoNo(flowId: string | null, nodeId: string | null) {
  const { fonte } = useFluxosFonte();
  return useQuery({
    queryKey: chave.clientesNoNo(flowId, nodeId),
    enabled: Boolean(flowId && nodeId),
    queryFn: () => fonte.clientesNoNo(flowId!, nodeId!),
    retry: false,
  });
}

export function useFluxos(empresaId: string | null) {
  const { fonte } = useFluxosFonte();
  return useQuery({
    queryKey: chave.lista(empresaId),
    enabled: Boolean(empresaId),
    queryFn: () => fonte.listarFluxos(empresaId!),
    staleTime: 30_000,
    retry: false,
  });
}

export function useFluxoDetalhe(flowId: string | null) {
  const { fonte } = useFluxosFonte();
  return useQuery({
    queryKey: chave.detalhe(flowId),
    enabled: Boolean(flowId),
    queryFn: () => fonte.obterFluxo(flowId!),
    staleTime: 30_000,
    retry: false,
  });
}

/** Vários Flows de uma vez (visão da jornada completa); mesma chave do detalhe, reaproveita o cache. */
export function useFluxosDetalhes(flowIds: string[]) {
  const { fonte } = useFluxosFonte();
  return useQueries({
    queries: flowIds.map((flowId) => ({
      queryKey: chave.detalhe(flowId),
      queryFn: () => fonte.obterFluxo(flowId),
      staleTime: 30_000,
      retry: false,
    })),
  });
}

/** Contadores ao vivo: atualizam sozinhos a cada 15 segundos enquanto a tela está aberta. */
export function useFluxoContagens(flowId: string | null, graph: FluxoGraph | null) {
  const { fonte } = useFluxosFonte();
  return useQuery({
    queryKey: chave.contagens(flowId),
    enabled: Boolean(flowId && graph),
    queryFn: () => fonte.contagensAoVivo(flowId!, graph!),
    refetchInterval: 15_000,
    retry: false,
  });
}

export function useFluxoExecucoes(empresaId: string | null, flowId: string | null) {
  const { fonte } = useFluxosFonte();
  return useQuery({
    queryKey: chave.execucoes(empresaId, flowId),
    enabled: Boolean(empresaId),
    queryFn: () => fonte.listarExecucoes(empresaId!, flowId),
    refetchInterval: 30_000,
    retry: false,
  });
}

export function useSupervisorProblemas(empresaId: string | null) {
  const { fonte } = useFluxosFonte();
  return useQuery({
    queryKey: chave.problemas(empresaId),
    enabled: Boolean(empresaId),
    queryFn: () => fonte.problemasDoSupervisor(empresaId!),
    refetchInterval: 60_000,
    retry: false,
  });
}

export function useFluxoMutations(empresaId: string | null, flowId: string | null) {
  const { fonte } = useFluxosFonte();
  const queryClient = useQueryClient();
  const invalidar = () => {
    void queryClient.invalidateQueries({ queryKey: chave.lista(empresaId) });
    void queryClient.invalidateQueries({ queryKey: chave.detalhe(flowId) });
  };

  const salvarRascunho = useMutation({
    mutationFn: ({ graph, note }: { graph: FluxoGraph; note: string | null }) =>
      fonte.salvarRascunho(flowId!, graph, note),
    onSuccess: invalidar,
  });
  const publicar = useMutation({
    mutationFn: ({ versionId }: { versionId: string }) => fonte.publicar(flowId!, versionId),
    onSuccess: invalidar,
  });
  const pausar = useMutation({
    mutationFn: () => fonte.pausar(flowId!),
    onSuccess: invalidar,
  });
  const criar = useMutation({
    mutationFn: ({ name, productKey }: { name: string; productKey: string | null }) =>
      fonte.criarFluxo(empresaId!, name, productKey),
    onSuccess: () => void queryClient.invalidateQueries({ queryKey: chave.lista(empresaId) }),
  });
  const simular = useMutation({
    mutationFn: ({
      versionId,
      graph,
      lead,
    }: {
      versionId: string | null;
      graph: FluxoGraph;
      lead: FluxoLeadFicticio;
    }) => fonte.simular(flowId!, versionId, graph, lead),
  });

  const corrigir = useMutation({
    mutationFn: ({ problemaId }: { problemaId: string }) => fonte.corrigirProblema(problemaId),
    onSuccess: () => void queryClient.invalidateQueries({ queryKey: chave.problemas(empresaId) }),
  });

  return { salvarRascunho, publicar, pausar, criar, simular, corrigir };
}
