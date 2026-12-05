/**
 * Importador de bases novas da Base de Leads (planilha CSV ou Excel): mapeamento de colunas,
 * lotes e rótulos. Roda no navegador; o telefone só segue para o servidor da Eva em lotes de
 * até 200 linhas. A validação do celular, o dedup e a faixa são feitos no Cofre.
 */

export const BASE_IMPORT_FIELDS = [
  { key: "telefone", label: "Celular (WhatsApp)", required: true },
  { key: "cnpj", label: "CNPJ", required: false },
  { key: "nome", label: "Nome da empresa", required: false },
  { key: "cidade", label: "Cidade", required: false },
  { key: "uf", label: "UF", required: false },
  { key: "cnae", label: "Atividade (CNAE)", required: false },
  { key: "ifood", label: "Tem iFood (sim ou não)", required: false },
  { key: "mei", label: "É MEI (sim ou não)", required: false },
  { key: "optout", label: "Pediu para não receber (sim ou não)", required: false },
] as const;

export type BaseImportField = (typeof BASE_IMPORT_FIELDS)[number]["key"];
export type BaseImportMapping = Partial<Record<BaseImportField, string>>;
export type BaseImportRow = Partial<Record<BaseImportField, string>>;

export const BASE_IMPORT_BATCH_SIZE = 200;
export const BASE_IMPORT_MAX_ROWS = 100_000;

const norm = (value: string) =>
  value
    .normalize("NFD")
    .replace(/[̀-ͯ]/g, "")
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, " ")
    .trim();

const SYNONYMS: Record<BaseImportField, string[]> = {
  telefone: ["telefone", "celular", "whatsapp", "whats", "fone", "phone", "contato", "tel"],
  cnpj: ["cnpj", "cnpj cpf", "documento"],
  nome: ["nome", "razao social", "nome fantasia", "empresa", "estabelecimento", "name"],
  cidade: ["cidade", "municipio", "city"],
  uf: ["uf", "estado", "state"],
  cnae: ["cnae", "atividade", "cnae principal", "cnae fiscal"],
  ifood: ["ifood", "tem ifood", "no ifood"],
  mei: ["mei", "e mei", "eh mei", "microempreendedor"],
  optout: ["optout", "opt out", "nao receber", "descadastrado", "bloqueado", "nao perturbe"],
};

/** Sugere a coluna de cada campo pelo cabeçalho; a pessoa confere e ajusta na tela. */
export function guessMapping(headers: string[]): BaseImportMapping {
  const mapping: BaseImportMapping = {};
  const used = new Set<string>();
  for (const field of BASE_IMPORT_FIELDS) {
    const names = SYNONYMS[field.key];
    const exact = headers.find((h) => !used.has(h) && names.includes(norm(h)));
    const partial =
      exact ??
      headers.find((h) => !used.has(h) && names.some((n) => n.length > 3 && norm(h).includes(n)));
    if (partial) {
      mapping[field.key] = partial;
      used.add(partial);
    }
  }
  return mapping;
}

/** Aplica o mapeamento: só as colunas escolhidas, texto curto. Linha sem celular fica de fora. */
export function applyMapping(
  rows: Array<Record<string, unknown>>,
  mapping: BaseImportMapping,
): { rows: BaseImportRow[]; withoutPhone: number } {
  const out: BaseImportRow[] = [];
  let withoutPhone = 0;
  const phoneColumn = mapping.telefone;
  for (const raw of rows) {
    const phone = phoneColumn ? String(raw[phoneColumn] ?? "").trim() : "";
    if (!phone) {
      withoutPhone += 1;
      continue;
    }
    const row: BaseImportRow = {};
    for (const field of BASE_IMPORT_FIELDS) {
      const column = mapping[field.key];
      if (!column) continue;
      const value = raw[column];
      if (value == null || value === "") continue;
      row[field.key] = String(value).trim().slice(0, 160);
    }
    out.push(row);
  }
  return { rows: out, withoutPhone };
}

export function chunkRows<T>(rows: T[], size = BASE_IMPORT_BATCH_SIZE): T[][] {
  const batches: T[][] = [];
  for (let i = 0; i < rows.length; i += size) batches.push(rows.slice(i, i + size));
  return batches;
}

// ------------------------------------------------------------------ rótulos do painel

export const BAND_LABEL: Record<string, string> = {
  P1: "P1 · iFood com WhatsApp",
  P2: "P2 · MEI com WhatsApp",
  P3: "P3 · Demais",
};
export const SOURCE_LABEL: Record<string, string> = {
  ifood: "iFood",
  receita: "Receita Federal (MEI)",
  planilha: "Planilhas importadas",
};
export const REJECTED_LABEL: Record<string, string> = {
  celular_invalido: "celular inválido ou fixo",
  repetido_no_arquivo: "repetidos na planilha",
  linha_invalida: "linha ilegível",
};
export const EXIT_LABEL: Record<string, string> = {
  opt_out: "pediram para sair",
  baixa_receita: "tiveram baixa na Receita",
  numero_invalido: "têm número sem WhatsApp",
};
export const CHIP_STATE_LABEL: Record<string, string> = {
  ativo: "Checando",
  pausado: "Pausado por segurança",
  desconectado: "Desconectado",
  parado: "Parado",
};
export const CHIP_ERROR_LABEL: Record<string, string> = {
  limite_429: "O WhatsApp pediu para ir mais devagar",
  desconectado: "O chip caiu e precisa ser reconectado",
  numeros_com_erro: "Muitos números sem resposta",
  falha: "Falha na checagem",
  erro_interno: "Erro interno da rotina",
  rede_ou_tempo: "Sem resposta do servidor de WhatsApp",
  resposta_invalida: "Resposta inesperada do servidor",
};
export function chipErrorLabel(code: string | null): string {
  if (!code) return "";
  return (
    CHIP_ERROR_LABEL[code] ??
    (code.startsWith("http_") ? "O servidor recusou a checagem" : "Falha na checagem")
  );
}

export function rejectedSummary(rejected: Record<string, number>): string {
  const parts = Object.entries(rejected)
    .filter(([, n]) => n > 0)
    .map(([reason, n]) => `${n.toLocaleString("pt-BR")} ${REJECTED_LABEL[reason] ?? "recusados"}`);
  return parts.join(", ");
}
