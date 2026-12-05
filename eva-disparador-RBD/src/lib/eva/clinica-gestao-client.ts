import { useQuery } from "@tanstack/react-query";
import { evaRpc } from "@/integrations/supabase/rpc";

export type ClinicaGestaoOrigem = {
  origem: string;
  canal: string | null;
  utmSource: string | null;
  site: boolean;
  preCadastro: number;
  cadastroPortal: number;
  consultaGratis: number;
  planoPago: number;
};

export type ClinicaGestaoUnidade = {
  unidadeId: string;
  nome: string;
  codigo: string;
  vidas: number;
  receitaCentavos: number;
  leadsRecebidos: number;
  clientesPagantes: number;
  conversaoPct: number | null;
};

export type ClinicaGestaoResumo = {
  empresaId: string;
  mes: string;
  resultado: {
    vidasAtivas: number;
    vidasMesAnterior: number;
    variacaoVidas: number;
    receitaCentavos: number;
    custoPorVidaCentavos: number | null;
    custoLsxCentavos: number | null;
    referenciaLsx: string | null;
    repasseCentavos: number;
    repasseCongeladoCentavos: number;
    repasseLinhasSemBase: number;
    repasseBps: number;
    margemCentavos: number | null;
  };
  funil: { preCadastro: number; cadastroPortal: number; consultaGratis: number; planoPago: number };
  porOrigem: ClinicaGestaoOrigem[];
  porUnidade: ClinicaGestaoUnidade[];
  somenteLeitura: true;
  externalEffects: false;
};

/** Erro da RPC com o código do Postgres (ex.: 42501 = sem acesso). */
export class ClinicaGestaoErro extends Error {
  code?: string;
  constructor(message: string, code?: string) {
    super(message);
    this.name = "ClinicaGestaoErro";
    this.code = code;
  }
}

/** Quem não tem leitura gerencial do Financeiro não vê a gestão: não é erro para mostrar. */
export function isClinicaGestaoSemAcesso(error: unknown): boolean {
  if (!error || typeof error !== "object") return false;
  const { message, code } = error as { message?: unknown; code?: unknown };
  return (
    code === "42501" ||
    (typeof message === "string" && message.includes("clinica_gestao_sem_acesso"))
  );
}

/** Primeiro dia do mês em São Paulo (YYYY-MM-01), como a função do banco espera. */
export function mesAtualGestao(now = new Date()): string {
  const parts = new Intl.DateTimeFormat("en-CA", {
    timeZone: "America/Sao_Paulo",
    year: "numeric",
    month: "2-digit",
  }).formatToParts(now);
  const year = parts.find((p) => p.type === "year")?.value ?? String(now.getFullYear());
  const month = parts.find((p) => p.type === "month")?.value ?? "01";
  return `${year}-${month}-01`;
}

export function useClinicaGestaoResumo(empresaId?: string | null, mes?: string) {
  return useQuery({
    queryKey: ["eva-clinica-gestao-resumo", empresaId ?? null, mes ?? null],
    enabled: Boolean(empresaId),
    staleTime: 30_000,
    retry: false,
    queryFn: async () => {
      const { data, error } = await evaRpc("eva_clinica_gestao_resumo", {
        p_empresa: empresaId as string,
        p_mes: mes ?? null,
      });
      if (error) {
        throw new ClinicaGestaoErro(
          error.message || "eva_clinica_gestao_resumo_failed",
          error.code,
        );
      }
      const resumo = data as ClinicaGestaoResumo | null;
      if (!resumo || resumo.somenteLeitura !== true || resumo.externalEffects !== false) {
        throw new Error("Resposta inesperada da gestão da MobiMedical.");
      }
      return resumo;
    },
  });
}
