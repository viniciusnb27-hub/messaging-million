// Modelos oficiais (templates/imports/luto). A tela oferece o download do
// mesmo arquivo usado nos testes, para não haver duas versões do modelo.
import contratos from "../../../../../../templates/imports/luto/contratos.csv?raw";
import dependentes from "../../../../../../templates/imports/luto/dependentes.csv?raw";
import mensalidades from "../../../../../../templates/imports/luto/mensalidades.csv?raw";
import planos from "../../../../../../templates/imports/luto/planos.csv?raw";
import titulares from "../../../../../../templates/imports/luto/titulares.csv?raw";
import vendedores from "../../../../../../templates/imports/luto/vendedores.csv?raw";
import type { LutoFileKind } from "./types";

export const lutoTemplates: Record<LutoFileKind, string> = {
  titulares,
  dependentes,
  planos,
  contratos,
  mensalidades,
  vendedores,
};

/** URL para baixar o modelo; o BOM faz o Excel abrir acentos corretamente. */
export function lutoTemplateDownloadUrl(kind: LutoFileKind): string {
  return `data:text/csv;charset=utf-8,${encodeURIComponent(`\uFEFF${lutoTemplates[kind]}`)}`;
}
