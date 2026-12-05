import { evaRpc } from "@/integrations/supabase/rpc";
import { looseDb } from "./campaign-actions-client";
import {
  PECAS_INICIAIS,
  SEGMENTOS_INICIAIS,
} from "../../../../supabase/functions/_shared/mensagensVariadasBiblioteca";
import {
  lerArvore,
  lerHistorico,
  type Arvore,
  type Audiencia,
  type ConfigRow,
  type Etapa,
  type FaixaHorario,
  type HistoricoItem,
  type Parte,
} from "./message-library";

export type {
  Arvore,
  Audiencia,
  ConfigRow,
  Etapa,
  FaixaHorario,
  HistoricoItem,
  Parte,
  PecaRow,
  SegmentoRow,
  StatusPeca,
} from "./message-library";

/**
 * Chamadas da aba "Biblioteca de mensagens". Tudo passa pelas funções do banco, que conferem
 * o papel (Diretoria ou gestor de marketing) e a empresa; o navegador só lê e pede.
 * `salvarSegmento` ainda usa `looseDb`: `horarioChuva` (Record<string, unknown>) não cabe em `Json`.
 */

export const PRODUTO_INICIAL = "mobimedical";

export type AcaoPeca = "aprovar" | "reprovar" | "pausar" | "reativar" | "arquivar";

export type DadosPeca = {
  segmento: string;
  etapa: Etapa;
  parte: Parte;
  texto: string;
  fatos: string[];
  followupAposHoras?: 24 | 72 | null;
  produto?: string;
};

export type DadosSegmento = {
  slug: string;
  nome: string;
  audiencia: Audiencia;
  cnaes: string[];
  ordem: number;
  horarios: FaixaHorario[];
  horarioChuva: Record<string, unknown> | null;
  ativo: boolean;
  produto?: string;
};

type ErroDoBanco = { message?: string; code?: string } | null;

/** Erro com o código do banco, para a tela traduzir em português (explicarErro). */
export class ErroBiblioteca extends Error {
  readonly code: string;
  constructor(erro: ErroDoBanco) {
    super(erro?.message ?? "falha");
    this.name = "ErroBiblioteca";
    this.code = erro?.code ?? "";
  }
}

function conferir(erro: ErroDoBanco): void {
  if (erro) throw new ErroBiblioteca(erro);
}

export async function carregarArvore(
  empresaId: string,
  produto: string = PRODUTO_INICIAL,
): Promise<Arvore> {
  const { data, error } = await evaRpc("eva_mv_arvore", {
    p_empresa: empresaId,
    p_produto: produto,
  });
  conferir(error);
  return lerArvore(data);
}

/** Prepara a biblioteca inicial para revisão; todas as peças entram aguardando aprovação. */
export async function prepararBibliotecaInicial(empresaId: string): Promise<void> {
  const segmentos = SEGMENTOS_INICIAIS.map((segmento) => ({
    slug: segmento.slug,
    nome: segmento.nome,
    audiencia: segmento.audiencia,
    cnaes: segmento.cnaes,
    ordem: segmento.ordem,
    horarios: segmento.horarios,
    ativo: true,
  }));
  const pecas = PECAS_INICIAIS.map((peca) => ({
    produto: peca.produto,
    segmento: peca.segmento,
    etapa: peca.etapa,
    parte: peca.parte,
    texto: peca.texto,
    fatos: peca.fatos,
    followup_apos_horas: peca.followupAposHoras ?? null,
  }));
  const { error } = await evaRpc("eva_mv_biblioteca_inicializar", {
    p_empresa: empresaId,
    p_segmentos: segmentos,
    p_pecas: pecas,
  });
  conferir(error);
}

/** Cria (pecaId nulo) ou edita uma peça. Devolve o id da peça. */
export async function salvarPeca(
  empresaId: string,
  pecaId: string | null,
  dados: DadosPeca,
): Promise<string> {
  const { followupAposHoras, ...resto } = dados;
  const { data, error } = await evaRpc("eva_mv_peca_salvar", {
    p_empresa: empresaId,
    p_peca_id: pecaId,
    // A RPC lê as chaves em snake_case, como a carga inicial acima.
    p_dados: {
      ...resto,
      followup_apos_horas: followupAposHoras ?? null,
      produto: dados.produto ?? PRODUTO_INICIAL,
    },
  });
  conferir(error);
  return typeof data === "string" ? data : (pecaId ?? "");
}

export async function mudarSituacaoPeca(
  pecaId: string,
  acao: AcaoPeca,
  motivo: string | null = null,
): Promise<void> {
  const { error } = await evaRpc("eva_mv_peca_status", {
    p_peca: pecaId,
    p_acao: acao,
    p_motivo: motivo,
  });
  conferir(error);
}

export async function duplicarPeca(pecaId: string): Promise<string> {
  const { data, error } = await evaRpc("eva_mv_peca_duplicar", { p_peca: pecaId });
  conferir(error);
  return typeof data === "string" ? data : "";
}

export async function carregarHistorico(pecaId: string): Promise<HistoricoItem[]> {
  const { data, error } = await evaRpc("eva_mv_peca_historico", { p_peca: pecaId });
  conferir(error);
  return lerHistorico(data);
}

export async function voltarParaVersao(pecaId: string, historicoId: string): Promise<void> {
  const { error } = await evaRpc("eva_mv_peca_rollback", {
    p_peca: pecaId,
    p_historico_id: historicoId,
  });
  conferir(error);
}

export async function salvarSegmento(empresaId: string, dados: DadosSegmento): Promise<void> {
  const { error } = await looseDb.rpc("eva_mv_segmento_salvar", {
    p_empresa: empresaId,
    p_dados: { ...dados, produto: dados.produto ?? PRODUTO_INICIAL },
  });
  conferir(error);
}

export async function ordenarSegmentos(
  empresaId: string,
  slugs: string[],
  produto: string = PRODUTO_INICIAL,
): Promise<void> {
  const { error } = await evaRpc("eva_mv_segmentos_ordenar", {
    p_empresa: empresaId,
    p_produto: produto,
    p_slugs: slugs,
  });
  conferir(error);
}

export async function arquivarSegmento(
  empresaId: string,
  slug: string,
  produto: string = PRODUTO_INICIAL,
): Promise<void> {
  const { error } = await evaRpc("eva_mv_segmento_arquivar", {
    p_empresa: empresaId,
    p_produto: produto,
    p_slug: slug,
  });
  conferir(error);
}

export async function salvarConfiguracao(empresaId: string, config: ConfigRow): Promise<void> {
  const { error } = await evaRpc("eva_mv_config_salvar", {
    p_empresa: empresaId,
    p_dados: {
      aprendizadoAtivo: config.aprendizadoAtivo,
      tetoPct: config.tetoPct,
      amostraMinima: config.amostraMinima,
      limiarSairPct: config.limiarSairPct,
      limiarBloqueioPct: config.limiarBloqueioPct,
    },
  });
  conferir(error);
}
