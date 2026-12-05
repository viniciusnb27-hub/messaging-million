import type { LutoFileKind } from "./types";

export interface LutoColumnSpec {
  key: string;
  required: boolean;
  /** Outros nomes aceitos no cabeçalho, já normalizados. */
  aliases?: string[];
}

export interface LutoFileSpec {
  kind: LutoFileKind;
  fileName: string;
  title: string;
  description: string;
  /** O arquivo precisa ser enviado para a simulação valer. */
  requiredFile: boolean;
  columns: LutoColumnSpec[];
}

const column = (key: string, required: boolean, aliases: string[] = []): LutoColumnSpec => ({
  key,
  required,
  aliases,
});

const observations = column("observacoes", false, ["observacao", "obs"]);

export const lutoFileSpecs: Record<LutoFileKind, LutoFileSpec> = {
  titulares: {
    kind: "titulares",
    fileName: "titulares.csv",
    title: "Titulares e famílias",
    description: "Uma linha por família, com os dados do titular do plano.",
    requiredFile: true,
    columns: [
      column("codigo_familia", true, ["familia", "cod_familia", "codigo"]),
      column("nome", true, ["nome_completo", "nome_titular", "titular"]),
      column("cpf", true, ["cpf_titular", "documento"]),
      column("data_nascimento", false, ["nascimento", "dt_nascimento"]),
      column("telefone", false, ["celular", "whatsapp", "fone"]),
      column("email", false, ["e_mail"]),
      column("cep", false),
      column("endereco", false, ["logradouro", "rua"]),
      column("numero", false, ["n"]),
      column("complemento", false),
      column("bairro", false),
      column("cidade", false, ["municipio"]),
      column("uf", false, ["estado"]),
      observations,
    ],
  },
  dependentes: {
    kind: "dependentes",
    fileName: "dependentes.csv",
    title: "Dependentes",
    description: "Uma linha por dependente, ligada à família pelo codigo_familia.",
    requiredFile: false,
    columns: [
      column("codigo_familia", true, ["familia", "cod_familia"]),
      column("nome", true, ["nome_completo", "nome_dependente"]),
      column("cpf", false, ["cpf_dependente", "documento"]),
      column("data_nascimento", true, ["nascimento", "dt_nascimento"]),
      column("parentesco", true, ["grau_parentesco", "vinculo"]),
      column("cobertura_funeral", false, ["funeral"]),
      column("cobertura_telemedicina", false, ["telemedicina"]),
      column("data_inclusao", false, ["inclusao"]),
      observations,
    ],
  },
  planos: {
    kind: "planos",
    fileName: "planos.csv",
    title: "Planos",
    description: "Catálogo de planos vendidos, com valor mensal e limite de dependentes.",
    requiredFile: false,
    columns: [
      column("codigo_plano", true, ["plano", "cod_plano", "codigo"]),
      column("nome_plano", true, ["nome", "descricao"]),
      column("valor_mensal", true, ["mensalidade", "valor"]),
      column("valor_adesao", false, ["adesao", "taxa_adesao"]),
      column("parcelas_adesao", false, ["n_parcelas_adesao"]),
      column("max_dependentes", false, ["limite_dependentes", "dependentes"]),
      column("carencia_dias", false, ["carencia"]),
      column("inclui_telemedicina", false, ["telemedicina"]),
      observations,
    ],
  },
  contratos: {
    kind: "contratos",
    fileName: "contratos.csv",
    title: "Contratos",
    description: "Um contrato por família, com plano, situação e vendedor.",
    requiredFile: false,
    columns: [
      column("numero_contrato", true, ["contrato", "n_contrato", "numero"]),
      column("codigo_familia", true, ["familia", "cod_familia"]),
      column("codigo_plano", true, ["plano", "cod_plano"]),
      column("data_adesao", true, ["adesao", "data_contrato", "inicio"]),
      column("dia_vencimento", true, ["vencimento", "dia_pagamento"]),
      column("situacao", true, ["status"]),
      column("data_cancelamento", false, ["cancelamento"]),
      column("codigo_vendedor", false, ["vendedor", "cod_vendedor"]),
      column("valor_mensal", false, ["mensalidade"]),
      column("forma_pagamento", false, ["pagamento", "meio_pagamento"]),
      column("multa_atraso", false, ["multa", "multa_percentual"]),
      column("juros_mora_mensal", false, ["juros_mora", "mora_mensal", "mora"]),
      observations,
    ],
  },
  mensalidades: {
    kind: "mensalidades",
    fileName: "mensalidades.csv",
    title: "Mensalidades",
    description: "Mensalidades pagas e em aberto de cada contrato.",
    requiredFile: false,
    columns: [
      column("numero_contrato", true, ["contrato", "n_contrato"]),
      column("competencia", false, ["mes_referencia", "referencia", "mes"]),
      column("vencimento", true, ["data_vencimento"]),
      column("valor", true, ["valor_mensalidade"]),
      column("valor_pago", false, ["pago"]),
      column("data_pagamento", false, ["pagamento", "data_pago"]),
      column("forma_pagamento", false, ["meio_pagamento"]),
      observations,
    ],
  },
  vendedores: {
    kind: "vendedores",
    fileName: "vendedores.csv",
    title: "Vendedores",
    description: "Equipe de vendas, para ligar cada contrato a quem vendeu.",
    requiredFile: false,
    columns: [
      column("codigo_vendedor", true, ["vendedor", "cod_vendedor", "codigo"]),
      column("nome", true, ["nome_completo"]),
      column("cpf", false),
      column("telefone", false, ["celular", "whatsapp", "fone"]),
      column("email", false, ["e_mail"]),
      column("equipe", false, ["time"]),
      column("situacao", false, ["status"]),
    ],
  },
};
