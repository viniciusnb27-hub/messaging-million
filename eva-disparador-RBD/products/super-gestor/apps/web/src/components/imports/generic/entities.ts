import type { EntityDef, EntityField, GenericEntityKind } from "./types";

const f = (
  key: string,
  label: string,
  kind: EntityField["kind"],
  required: boolean,
  aliases: string[] = [],
  options?: string[],
): EntityField => ({ key, label, kind, required, aliases, ...(options ? { options } : {}) });

const notes = f("observacoes", "Observações", "text", false, ["observacao", "obs"]);

export const genericEntities: Record<GenericEntityKind, EntityDef> = {
  contrapartes: {
    kind: "contrapartes",
    label: "Contrapartes (clientes e fornecedores)",
    keyFields: ["documento"],
    fields: [
      f("codigo", "Código", "text", false, ["codigo_cliente", "cod"]),
      f("nome", "Nome ou razão social", "text", true, ["nome_completo", "razao_social"]),
      f("documento", "CPF ou CNPJ", "document", true, ["cpf_cnpj", "cpf", "cnpj"]),
      f("telefone", "Telefone", "phone", false, ["celular", "whatsapp", "fone"]),
      f("email", "E-mail", "email", false, ["e_mail"]),
      notes,
    ],
  },
  imoveis: {
    kind: "imoveis",
    label: "Imóveis",
    keyFields: ["codigo"],
    fields: [
      f("codigo", "Código", "text", true, ["cod_imovel", "codigo_imovel", "matricula"]),
      f("descricao", "Descrição", "text", true, ["nome", "imovel"]),
      f("tipo", "Tipo", "text", false, ["categoria"]),
      f("endereco", "Endereço", "text", true, ["logradouro"]),
      f("cidade", "Cidade", "text", false, ["municipio"]),
      f("uf", "UF", "text", false, ["estado"]),
      f("area_m2", "Área (m²)", "integer", false, ["area", "metragem"]),
      f("valor_aluguel", "Valor do aluguel", "money", false, ["aluguel", "valor_locacao"]),
      f("valor_venda", "Valor de venda", "money", false, ["preco_venda"]),
      notes,
    ],
  },
  veiculos: {
    kind: "veiculos",
    label: "Veículos",
    keyFields: ["placa"],
    fields: [
      f("codigo", "Código", "text", false, ["codigo_veiculo", "cod_veiculo"]),
      f("placa", "Placa", "plate", true),
      f("renavam", "RENAVAM", "renavam", false),
      f("chassi", "Chassi", "chassis", false),
      f("marca", "Marca", "text", true, ["fabricante", "montadora"]),
      f("modelo", "Modelo", "text", true),
      f("ano_fabricacao", "Ano de fabricação", "integer", true, ["ano_fab"]),
      f("ano_modelo", "Ano do modelo", "integer", true, ["ano_mod"]),
      f("cor", "Cor", "text", false),
      f("quilometragem", "Quilometragem", "integer", false, ["km"]),
      f("valor_compra", "Valor de compra", "money", false, ["custo_aquisicao"]),
      f("data_compra", "Data de compra", "date", false, ["data_aquisicao"]),
    ],
  },
  locacoes: {
    kind: "locacoes",
    label: "Locações",
    keyFields: ["numero_contrato"],
    fields: [
      f("numero_contrato", "Número do contrato", "text", true, ["contrato", "n_contrato"]),
      f("locatario_documento", "CPF/CNPJ do locatário", "document", true, [
        "documento",
        "cpf_cnpj",
        "cliente",
      ]),
      f("bem_codigo", "Código ou placa do bem", "text", true, ["placa", "imovel", "veiculo"]),
      f("data_inicio", "Início", "date", true, ["inicio"]),
      f("data_fim", "Fim", "date", false, ["fim", "data_termino"]),
      f("valor", "Valor do período", "money", true, ["valor_semanal", "valor_mensal", "aluguel"]),
      f("periodicidade", "Periodicidade", "enum", false, ["frequencia"], ["semanal", "mensal"]),
      f("caucao", "Caução", "money", false, ["valor_caucao", "deposito"]),
      notes,
    ],
  },
  vendas: {
    kind: "vendas",
    label: "Vendas parceladas",
    keyFields: ["numero_contrato"],
    fields: [
      f("numero_contrato", "Número do contrato", "text", true, ["contrato", "n_contrato"]),
      f("cliente_documento", "CPF/CNPJ do cliente", "document", true, [
        "documento",
        "cpf_cnpj",
        "cliente",
      ]),
      f("bem_codigo", "Código ou placa do bem", "text", true, ["placa", "imovel", "veiculo"]),
      f("data_venda", "Data da venda", "date", true),
      f("valor_venda", "Valor da venda", "money", true, ["preco_venda"]),
      f("valor_entrada", "Entrada", "money", false, ["entrada"]),
      f("taxa_juros_mensal", "Juros mensal (%)", "percent", false, ["taxa", "juros"]),
      f("numero_parcelas", "Número de parcelas", "integer", true, ["parcelas", "qtd_parcelas"]),
      f("data_primeira_parcela", "Primeiro vencimento", "date", true, ["primeiro_vencimento"]),
      notes,
    ],
  },
  recebiveis: {
    kind: "recebiveis",
    label: "Recebíveis (parcelas)",
    keyFields: ["numero_contrato", "numero_parcela"],
    fields: [
      f("numero_contrato", "Número do contrato", "text", true, ["contrato", "n_contrato"]),
      f("numero_parcela", "Parcela", "integer", true, ["parcela", "n_parcela", "sequencia"]),
      f("vencimento", "Vencimento", "date", true, ["data_vencimento"]),
      f("valor", "Valor", "money", true, ["valor_parcela"]),
      f("valor_pago", "Valor pago", "money", false, ["pago"]),
      f("data_pagamento", "Data do pagamento", "date", false, ["pagamento", "data_pago"]),
      notes,
    ],
  },
};
