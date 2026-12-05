// Modelos oficiais (templates/imports/celomar). A tela oferece o download do
// mesmo arquivo usado nos testes, para não haver duas versões do modelo.
import clientes from "../../../../../../templates/imports/celomar/clientes.csv?raw";
import locacoes from "../../../../../../templates/imports/celomar/locacoes.csv?raw";
import parcelas from "../../../../../../templates/imports/celomar/parcelas.csv?raw";
import veiculos from "../../../../../../templates/imports/celomar/veiculos.csv?raw";
import vendas from "../../../../../../templates/imports/celomar/vendas.csv?raw";
import type { CelomarFileKind } from "./types";

export const celomarTemplates: Record<CelomarFileKind, string> = {
  clientes,
  veiculos,
  vendas,
  parcelas,
  locacoes,
};

/** URL para baixar o modelo; o BOM faz o Excel abrir acentos corretamente. */
export function templateDownloadUrl(kind: CelomarFileKind): string {
  return `data:text/csv;charset=utf-8,${encodeURIComponent(`\uFEFF${celomarTemplates[kind]}`)}`;
}
