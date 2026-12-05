import { normalizeHeader, type CsvTable } from "../celomar/csv";
import type { ColumnMapping, EntityDef, EntityField } from "./types";

type Headers = Pick<CsvTable, "headers" | "rawHeaders">;

/** Nomes aceitos para o campo, normalizados: chave e rótulo primeiro, depois apelidos. */
function exactNames(field: EntityField): string[] {
  return [normalizeHeader(field.key), normalizeHeader(field.label)];
}

/**
 * Sugere o mapeamento pelo nome do cabeçalho. Cada coluna do arquivo vai para
 * no máximo um campo; nome exato vence apelido.
 */
export function suggestMapping(entity: EntityDef, table: Headers): ColumnMapping {
  const mapping: ColumnMapping = {};
  const used = new Set<number>();
  for (const pass of ["exact", "alias"] as const) {
    for (const field of entity.fields) {
      if (mapping[field.key]) continue;
      const wanted = pass === "exact" ? exactNames(field) : (field.aliases ?? []);
      const index = table.headers.findIndex((header, i) => !used.has(i) && wanted.includes(header));
      const raw = table.rawHeaders[index];
      if (index >= 0 && raw !== undefined) {
        used.add(index);
        mapping[field.key] = raw;
      }
    }
  }
  return mapping;
}

/** Tira do mapeamento campos desconhecidos e colunas que não existem no arquivo. */
export function sanitizeMapping(
  entity: EntityDef,
  table: Headers,
  mapping: ColumnMapping,
): ColumnMapping {
  const known = new Set(entity.fields.map((field) => field.key));
  const result: ColumnMapping = {};
  for (const [fieldKey, source] of Object.entries(mapping)) {
    if (!known.has(fieldKey) || !source) continue;
    const raw = table.rawHeaders[table.headers.indexOf(normalizeHeader(source))];
    if (raw !== undefined) result[fieldKey] = raw;
  }
  return result;
}

/** Campos obrigatórios sem coluna e sem valor padrão. */
export function unmappedRequired(
  entity: EntityDef,
  mapping: ColumnMapping,
  defaults: Record<string, string> = {},
): string[] {
  return entity.fields
    .filter((field) => field.required && !mapping[field.key] && !(defaults[field.key] ?? "").trim())
    .map((field) => field.key);
}

export interface MappedRow {
  line: number;
  /** Campo -> texto cru da célula (ou valor padrão quando vazia). */
  raw: Record<string, string>;
}

/** Aplica o mapeamento às linhas do arquivo. */
export function applyMapping(
  entity: EntityDef,
  table: CsvTable,
  mapping: ColumnMapping,
  defaults: Record<string, string> = {},
): MappedRow[] {
  const source: Record<string, string> = {};
  for (const [fieldKey, header] of Object.entries(mapping))
    source[fieldKey] = normalizeHeader(header);
  return table.rows.map((row) => {
    const raw: Record<string, string> = {};
    for (const field of entity.fields) {
      const column = source[field.key];
      const cell = column ? (row.values[column] ?? "").trim() : "";
      raw[field.key] = cell || (defaults[field.key] ?? "").trim();
    }
    return { line: row.line, raw };
  });
}
