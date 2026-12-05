// Ponto de integração da renovação mensal com a Luna.
// Este módulo prepara o contexto e a fila de aprovação, mas não chama serviços de IA.
import { resolveEconomyOpenAiModel } from "./openai-economy.ts";

export type PecaRenovada = {
  produto: "mobimedical";
  segmento: string;
  etapa: "abertura" | "pos_resposta" | "followup";
  parte: "saudacao" | "gancho" | "beneficio" | "pergunta";
  texto: string;
  fatos: string[];
  status: "aguardando_aprovacao";
  origem: "luna";
};

export type ContextoRenovacao = {
  modelo: string;
  periodicidade: "mensal";
  destino: "aguardando_aprovacao";
  segmentos: string[];
  pecasVencedoras: Array<Pick<PecaRenovada, "segmento" | "etapa" | "parte" | "texto">>;
};

/**
 * Constrói somente os dados de entrada para o adaptador futuro da Luna. A renovação permanece
 * desligada até existir um chamador explícito e credenciado; este arquivo nunca faz fetch.
 */
export function prepararContextoRenovacaoMensal(input: {
  segmentos: string[];
  pecasVencedoras: ContextoRenovacao["pecasVencedoras"];
}): ContextoRenovacao {
  return {
    modelo: resolveEconomyOpenAiModel(),
    periodicidade: "mensal",
    destino: "aguardando_aprovacao",
    segmentos: [...new Set(input.segmentos)],
    pecasVencedoras: input.pecasVencedoras.map((peca) => ({ ...peca })),
  };
}

/** Marca propostas produzidas por um adaptador futuro como pendentes; não as aprova nem salva. */
export function propostasParaAprovacao(
  propostas: Array<Omit<PecaRenovada, "status" | "origem">>,
): PecaRenovada[] {
  return propostas.map((peca) => ({
    ...peca,
    produto: "mobimedical",
    status: "aguardando_aprovacao",
    origem: "luna",
    fatos: [...new Set(peca.fatos)],
  }));
}
