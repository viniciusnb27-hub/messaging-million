import type { FluxoDetalhe, FluxoGraph, FluxoResumo } from "./types";

/**
 * Jornada completa: os Flows de sistema na ordem em que o cliente passa por eles
 * (entrada → venda → cobrança → pós-venda). A lista do banco não traz a chave de sistema,
 * então a ordem sai do nome; Flow de sistema com nome desconhecido vai para o fim.
 */
function semAcento(texto: string): string {
  return texto.normalize("NFD").replace(/[̀-ͯ]/g, "").toLowerCase();
}

export function etapaDaJornada(nome: string): number {
  const n = semAcento(nome);
  if (/pos[\s-]?venda/.test(n)) return 3;
  if (n.includes("entrada")) return 0;
  if (n.includes("cobranca")) return 2;
  if (n.includes("venda")) return 1;
  return 4;
}

export function fluxosDaJornada(lista: FluxoResumo[]): FluxoResumo[] {
  return lista
    .filter((f) => f.kind === "SISTEMA")
    .map((f, i) => ({ f, i }))
    .sort((a, b) => etapaDaJornada(a.f.name) - etapaDaJornada(b.f.name) || a.i - b.i)
    .map(({ f }) => f);
}

/** A versão que vale: a publicada, senão a mais recente. */
export function grafoVigente(detalhe: FluxoDetalhe | undefined): FluxoGraph | null {
  if (!detalhe) return null;
  const versao =
    detalhe.versions.find((v) => v.id === detalhe.flow.current_version_id) ??
    detalhe.versions[0] ??
    null;
  return versao?.graph ?? null;
}
