export type GenericEntityKind =
  "imoveis" | "veiculos" | "locacoes" | "vendas" | "recebiveis" | "contrapartes";

export const genericEntityKinds: readonly GenericEntityKind[] = [
  "imoveis",
  "veiculos",
  "locacoes",
  "vendas",
  "recebiveis",
  "contrapartes",
];

export type FieldKind =
  | "text"
  | "money"
  | "percent"
  | "integer"
  | "date"
  | "document"
  | "plate"
  | "phone"
  | "email"
  | "renavam"
  | "chassis"
  | "enum";

export interface EntityField {
  key: string;
  label: string;
  kind: FieldKind;
  required: boolean;
  /** Outros nomes aceitos no cabeçalho, já normalizados. */
  aliases?: string[];
  /** Valores aceitos quando `kind` é `enum` (comparação sem acento e sem caixa). */
  options?: string[];
}

export interface EntityDef {
  kind: GenericEntityKind;
  label: string;
  /** Campos que identificam a linha; repetidos no arquivo viram erro de duplicidade. */
  keyFields: string[];
  fields: EntityField[];
}

/** Campo da entidade -> nome do cabeçalho no arquivo, como veio (sem normalizar). */
export type ColumnMapping = Record<string, string>;

/** Mapeamento salvo por tenant (tabela `import_mapping_profiles`). */
export interface MappingPreset {
  code: string;
  name: string;
  entity: GenericEntityKind;
  mapping: ColumnMapping;
  /** Valor fixo para campos ausentes na planilha (campo -> texto como seria digitado). */
  defaults?: Record<string, string>;
  delimiter?: ";" | "," | "\t";
  headerRow?: number;
}

export type IssueSeverity = "erro" | "alerta";

export interface RowIssue {
  /** Linha no arquivo (cabeçalho = 1). */
  line: number;
  field?: string;
  severity: IssueSeverity;
  message: string;
}

export type TypedValue = string | number | null;

export interface DryRunRow {
  line: number;
  values: Record<string, TypedValue>;
  issues: RowIssue[];
  ready: boolean;
}

export interface GenericDryRunReport {
  entity: GenericEntityKind;
  totalRows: number;
  readyRows: number;
  errorRows: number;
  rows: DryRunRow[];
  issues: RowIssue[];
  errorCount: number;
  warningCount: number;
  /** Campos obrigatórios sem coluna mapeada nem valor padrão. */
  unmappedRequired: string[];
}
