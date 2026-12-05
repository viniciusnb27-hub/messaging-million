import type { CelomarFileKind } from "./types";

export interface ColumnSpec {
  key: string;
  required: boolean;
  /** Outros nomes aceitos no cabeçalho, já normalizados. */
  aliases?: string[];
}

export interface FileSpec {
  kind: CelomarFileKind;
  fileName: string;
  title: string;
  description: string;
  columns: ColumnSpec[];
}

const column = (key: string, required: boolean, aliases: string[] = []): ColumnSpec => ({
  key,
  required,
  aliases,
});

const termsColumns = [
  column("multa_atraso", false, ["multa", "multa_percentual"]),
  column("juros_mora_mensal", false, ["juros_mora", "mora_mensal", "mora"]),
  column("carencia_dias", false, ["carencia"]),
];

export const celomarFileSpecs: Record<CelomarFileKind, FileSpec> = {
  clientes: {
    kind: "clientes",
    fileName: "clientes.csv",
    title: "Clientes",
    description: "Clientes e motoristas, pessoa física ou empresa.",
    columns: [
      column("codigo_cliente", true, ["codigo", "cod_cliente"]),
      column("nome", true, ["nome_completo", "razao_social", "nome_razao_social"]),
      column("cpf_cnpj", true, ["cpf", "cnpj", "documento"]),
      column("telefone", false, ["celular", "whatsapp", "fone"]),
      column("email", false, ["e_mail"]),
      column("observacoes", false, ["observacao", "obs"]),
    ],
  },
  veiculos: {
    kind: "veiculos",
    fileName: "veiculos.csv",
    title: "Veículos",
    description: "Veículos vendidos ou alugados.",
    columns: [
      column("codigo_veiculo", true, ["codigo", "cod_veiculo"]),
      column("placa", true),
      column("renavam", false),
      column("chassi", false),
      column("marca", true, ["fabricante", "montadora"]),
      column("modelo", true),
      column("versao", false),
      column("ano_fabricacao", true, ["ano_fab"]),
      column("ano_modelo", true, ["ano_mod"]),
      column("cor", false),
      column("combustivel", false),
      column("quilometragem", false, ["km"]),
      column("valor_compra", false, ["custo_aquisicao", "valor_aquisicao"]),
      column("data_compra", false, ["data_aquisicao"]),
    ],
  },
  vendas: {
    kind: "vendas",
    fileName: "vendas.csv",
    title: "Vendas parceladas",
    description: "Entrada, valor financiado, taxa, parcelas e primeira data.",
    columns: [
      column("numero_contrato", true, ["contrato", "n_contrato", "numero"]),
      column("codigo_cliente", true, ["cliente"]),
      column("codigo_veiculo", true, ["veiculo"]),
      column("data_venda", true),
      column("valor_venda", true, ["preco_venda"]),
      column("valor_entrada", false, ["entrada"]),
      column("valor_financiado", true, ["financiado", "valor_parcelado"]),
      column("taxa_juros_mensal", false, ["taxa", "taxa_juros", "juros_mensal", "juros"]),
      column("numero_parcelas", true, [
        "n_parcelas",
        "qtd_parcelas",
        "quantidade_parcelas",
        "parcelas",
      ]),
      column("data_primeira_parcela", true, ["primeira_parcela", "primeiro_vencimento"]),
      column("periodicidade", false, ["frequencia"]),
      ...termsColumns,
      column("observacoes", false, ["observacao", "obs"]),
    ],
  },
  parcelas: {
    kind: "parcelas",
    fileName: "parcelas.csv",
    title: "Parcelas históricas",
    description: "Parcelas pagas e em aberto de vendas e locações.",
    columns: [
      column("numero_contrato", true, ["contrato", "n_contrato"]),
      column("numero_parcela", true, ["parcela", "n_parcela", "sequencia"]),
      column("vencimento", true, ["data_vencimento"]),
      column("valor", true, ["valor_parcela"]),
      column("valor_pago", false, ["pago"]),
      column("data_pagamento", false, ["pagamento", "data_pago"]),
      column("observacoes", false, ["observacao", "obs"]),
    ],
  },
  locacoes: {
    kind: "locacoes",
    fileName: "locacoes.csv",
    title: "Locações",
    description: "Valor semanal, caução, início e motorista.",
    columns: [
      column("numero_contrato", true, ["contrato", "n_contrato", "numero"]),
      column("codigo_cliente", true, ["cliente", "locatario"]),
      column("codigo_veiculo", true, ["veiculo"]),
      column("codigo_motorista", false, ["motorista"]),
      column("data_inicio", true, ["inicio"]),
      column("data_fim", false, ["fim", "data_termino"]),
      column("valor_semanal", true, ["semanal", "valor_semana"]),
      column("caucao", false, ["valor_caucao", "deposito"]),
      column("data_primeira_cobranca", false, ["primeira_cobranca"]),
      column("quilometragem_inicial", false, ["km_inicial"]),
      column("plataforma", false, ["app"]),
      ...termsColumns,
      column("observacoes", false, ["observacao", "obs"]),
    ],
  },
};
