import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { createRpcCaller } from "@/lib/eva/rpc";

/**
 * Telas da unidade da franquia (Trem 47 / F5a-2) sobre as RPCs da F8. Cada RPC responde
 * `enabled:false` com a flag da F8 desligada: a tela então não mostra nada. A RPC é a
 * autoridade de quem vê o quê (supervisor vê a unidade toda, vendedor só o dele).
 */
export const FLAG_FRANQUIA_EQUIPE = "eva.franquia_equipe";
export const FLAG_FRANQUIA_COMISSAO = "eva.franquia_comissao_regras";
export const FLAG_FRANQUIA_DESCONTO = "eva.franquia_desconto_aprovacao";
export const FLAG_FRANQUIA_AVISO = "eva.franquia_aviso_vendedor";

const rpc = createRpcCaller("eva_franquia_rpc_failed");

export type PainelUnidade = {
  enabled: boolean;
  businessUnitId?: string;
  unidade?: string;
  escopo?: "clevel" | "supervisor" | "vendedor";
  equipe?: Array<{
    userId: string;
    nome: string;
    papel: "supervisor" | "vendedor";
    ativo: boolean;
    tipoContrato: string | null;
    indicador: boolean;
    disponivel: boolean;
    metaCents: number | null;
    metaOrigem: string;
  }>;
  parametros?: { comissaoBps: number; gatilhoCltCents: number; metaPadraoCents: number };
};

export type ComissaoPrevista = {
  enabled: boolean;
  vendedores?: Array<{
    userId: string;
    nome: string;
    tipoContrato: string | null;
    producaoCents: number;
    vendasPagasNoMes: number;
    comissaoDoMesCents: number;
    comissaoPrevistaCents: number;
    status: string;
  }>;
  totais?: { comissaoDoMesCents: number; comissaoPrevistaCents: number };
};

export type PedidoDesconto = {
  pedidoId: string;
  leadId: string;
  lead: string;
  solicitadoPor: string;
  solicitante: string;
  descontoBps: number;
  motivo: string;
  status: "pendente" | "aprovado" | "recusado";
  decisor: string | null;
  nota: string | null;
};

export type AvisoFranquia = {
  avisoId: string;
  tipo: string;
  leadId: string | null;
  lead: string;
  criadoEm: string;
  lidoEm: string | null;
};

const unitArg = (unitId: string | null) => (unitId ? { p_business_unit_id: unitId } : {});

export function usePainelUnidade(empresaId: string | null, unitId: string | null, ativo = true) {
  return useQuery({
    queryKey: ["franquia-painel-unidade", empresaId, unitId],
    enabled: ativo && Boolean(empresaId),
    staleTime: 30_000,
    queryFn: () =>
      rpc<PainelUnidade>("eva_franquia_painel_unidade", {
        p_empresa_id: empresaId,
        ...unitArg(unitId),
      }),
  });
}

export function useComissaoPrevista(empresaId: string | null, unitId: string | null, ativo = true) {
  return useQuery({
    queryKey: ["franquia-comissao-prevista", empresaId, unitId],
    enabled: ativo && Boolean(empresaId),
    staleTime: 30_000,
    queryFn: () =>
      rpc<ComissaoPrevista>("eva_franquia_comissao_prevista", {
        p_empresa_id: empresaId,
        ...unitArg(unitId),
      }),
  });
}

export function useDescontos(empresaId: string | null, unitId: string | null, ativo = true) {
  return useQuery({
    queryKey: ["franquia-descontos", empresaId, unitId],
    enabled: ativo && Boolean(empresaId),
    staleTime: 15_000,
    queryFn: () =>
      rpc<{ enabled: boolean; pedidos?: PedidoDesconto[] }>("eva_franquia_descontos", {
        p_empresa_id: empresaId,
        ...unitArg(unitId),
      }),
  });
}

export function useSolicitarDesconto(empresaId: string | null, unitId: string | null) {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: (input: { leadId: string; descontoPercent: number; motivo: string }) =>
      rpc("eva_franquia_desconto_solicitar", {
        p_empresa_id: empresaId,
        p_business_unit_id: unitId,
        p_lead_id: input.leadId,
        p_desconto_bps: Math.round(input.descontoPercent * 100),
        p_motivo: input.motivo,
      }),
    onSuccess: () => queryClient.invalidateQueries({ queryKey: ["franquia-descontos", empresaId] }),
  });
}

export function useDecidirDesconto(empresaId: string | null) {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: (input: { pedidoId: string; aprovar: boolean; nota?: string }) =>
      rpc("eva_franquia_desconto_decidir", {
        p_empresa_id: empresaId,
        p_pedido_id: input.pedidoId,
        p_aprovar: input.aprovar,
        p_nota: input.nota ?? null,
      }),
    onSuccess: () => queryClient.invalidateQueries({ queryKey: ["franquia-descontos", empresaId] }),
  });
}

export function useMeusAvisos(empresaId: string | null, ativo: boolean) {
  return useQuery({
    queryKey: ["franquia-meus-avisos", empresaId],
    enabled: ativo && Boolean(empresaId),
    staleTime: 30_000,
    refetchInterval: 60_000,
    retry: false,
    queryFn: () =>
      rpc<{ enabled: boolean; avisos: AvisoFranquia[] }>("eva_franquia_meus_avisos", {
        p_empresa_id: empresaId,
        p_somente_nao_lidos: true,
      }),
  });
}

export function useMarcarAvisoLido(empresaId: string | null) {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: (avisoId: string) =>
      rpc("eva_franquia_aviso_lido", { p_empresa_id: empresaId, p_aviso_id: avisoId }),
    onSuccess: () =>
      queryClient.invalidateQueries({ queryKey: ["franquia-meus-avisos", empresaId] }),
  });
}

const ERROS: Record<string, string> = {
  franquia_sem_acesso: "Você não tem acesso a esta unidade.",
  franquia_desconto_desligado: "O pedido de desconto ainda não foi liberado.",
  franquia_desconto_invalido: "Informe o desconto (1% a 50%) e um motivo com pelo menos 5 letras.",
  franquia_lead_nao_encontrado: "Este lead não é da sua unidade ou não é seu.",
  franquia_desconto_auto_aprovacao: "Você não pode aprovar o próprio pedido.",
  franquia_desconto_ja_decidido: "Este pedido já foi decidido.",
};

export function descreverErroUnidade(error: unknown) {
  const message = error instanceof Error ? error.message : "";
  const code = Object.keys(ERROS).find((key) => message.includes(key));
  return code ? ERROS[code] : "Não foi possível concluir a ação.";
}

export const AVISO_TITULO: Record<string, string> = {
  lead_recebido: "Lead novo para você",
  lead_redistribuido: "Lead redistribuído para você",
};

export const tituloAviso = (tipo: string) => AVISO_TITULO[tipo] ?? "Aviso da unidade";
