import { celomarFileSpecs } from "../../celomar/spec";
import type { CelomarFileKind } from "../../celomar/types";
import type { GenericEntityKind, MappingPreset } from "../types";

/**
 * O layout do Celomar (cinco CSVs com nomes de coluna fixos) vira um preset
 * por arquivo. Ele continua gravando pelo fluxo próprio de contratos
 * (`celomar/`), que une clientes, veículos, vendas, parcelas e locações.
 */
export const CELOMAR_PRESET_CODE = "celomar";

const entityByFile: Record<CelomarFileKind, GenericEntityKind> = {
  clientes: "contrapartes",
  veiculos: "veiculos",
  vendas: "vendas",
  parcelas: "recebiveis",
  locacoes: "locacoes",
};

/** Campo genérico -> coluna do layout Celomar, por arquivo. */
const columnsByFile: Record<CelomarFileKind, Record<string, string>> = {
  clientes: {
    codigo: "codigo_cliente",
    nome: "nome",
    documento: "cpf_cnpj",
    telefone: "telefone",
    email: "email",
    observacoes: "observacoes",
  },
  veiculos: {
    codigo: "codigo_veiculo",
    placa: "placa",
    renavam: "renavam",
    chassi: "chassi",
    marca: "marca",
    modelo: "modelo",
    ano_fabricacao: "ano_fabricacao",
    ano_modelo: "ano_modelo",
    cor: "cor",
    quilometragem: "quilometragem",
    valor_compra: "valor_compra",
    data_compra: "data_compra",
  },
  vendas: {
    numero_contrato: "numero_contrato",
    cliente_documento: "codigo_cliente",
    bem_codigo: "codigo_veiculo",
    data_venda: "data_venda",
    valor_venda: "valor_venda",
    valor_entrada: "valor_entrada",
    taxa_juros_mensal: "taxa_juros_mensal",
    numero_parcelas: "numero_parcelas",
    data_primeira_parcela: "data_primeira_parcela",
    observacoes: "observacoes",
  },
  parcelas: {
    numero_contrato: "numero_contrato",
    numero_parcela: "numero_parcela",
    vencimento: "vencimento",
    valor: "valor",
    valor_pago: "valor_pago",
    data_pagamento: "data_pagamento",
    observacoes: "observacoes",
  },
  locacoes: {
    numero_contrato: "numero_contrato",
    locatario_documento: "codigo_cliente",
    bem_codigo: "codigo_veiculo",
    data_inicio: "data_inicio",
    data_fim: "data_fim",
    valor: "valor_semanal",
    caucao: "caucao",
    observacoes: "observacoes",
  },
};

/** Preset de um arquivo do layout Celomar (títulos vêm de `celomarFileSpecs`). */
export function celomarPreset(kind: CelomarFileKind): MappingPreset {
  return {
    code: `${CELOMAR_PRESET_CODE}-${kind}`,
    name: `Celomar — ${celomarFileSpecs[kind].title}`,
    entity: entityByFile[kind],
    mapping: { ...columnsByFile[kind] },
    delimiter: ";",
    headerRow: 1,
    ...(kind === "locacoes" ? { defaults: { periodicidade: "semanal" } } : {}),
  };
}

export const celomarPresets: MappingPreset[] = (
  Object.keys(celomarFileSpecs) as CelomarFileKind[]
).map(celomarPreset);
