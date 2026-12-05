import { normalizeHeader, type CsvTable } from "../celomar/csv";
import {
  parseChassis,
  parseDate,
  parseDocument,
  parseEmail,
  parseInteger,
  parseMoneyCents,
  parsePercentBasisPoints,
  parsePhone,
  parsePlate,
  parseRenavam,
  type FieldResult,
} from "../celomar/parsers";
import { applyMapping, unmappedRequired } from "./mapper";
import type {
  ColumnMapping,
  DryRunRow,
  EntityDef,
  EntityField,
  GenericDryRunReport,
  RowIssue,
  TypedValue,
} from "./types";

function parseField(field: EntityField, raw: string): FieldResult<TypedValue> {
  switch (field.kind) {
    case "money":
      return parseMoneyCents(raw);
    case "percent":
      return parsePercentBasisPoints(raw);
    case "integer":
      return parseInteger(raw, field.label);
    case "date":
      return parseDate(raw);
    case "plate":
      return parsePlate(raw);
    case "renavam":
      return parseRenavam(raw);
    case "chassis":
      return parseChassis(raw);
    case "phone":
      return parsePhone(raw);
    case "email":
      return parseEmail(raw);
    case "document": {
      const result = parseDocument(raw);
      return result.ok ? { ok: true, value: result.value.value } : result;
    }
    case "enum": {
      const wanted = normalizeHeader(raw);
      const hit = (field.options ?? []).find((option) => normalizeHeader(option) === wanted);
      return hit
        ? { ok: true, value: hit }
        : { ok: false, message: `Valor "${raw}" fora de: ${(field.options ?? []).join(", ")}.` };
    }
    default:
      return { ok: true, value: raw };
  }
}

export interface GenericDryRunInput {
  entity: EntityDef;
  table: CsvTable;
  mapping: ColumnMapping;
  defaults?: Record<string, string>;
}

/**
 * Simula a importação sem gravar nada: converte cada campo, aponta erros por
 * linha e acusa chaves repetidas no arquivo. Só linhas sem erro ficam prontas.
 */
export function runGenericDryRun(input: GenericDryRunInput): GenericDryRunReport {
  const { entity, table, mapping, defaults = {} } = input;
  const rows: DryRunRow[] = [];
  const issues: RowIssue[] = [];
  const seen = new Map<string, number>();

  for (const mapped of applyMapping(entity, table, mapping, defaults)) {
    const rowIssues: RowIssue[] = [];
    const values: Record<string, TypedValue> = {};
    const addError = (field: string | undefined, message: string) =>
      rowIssues.push({ line: mapped.line, field, severity: "erro", message });

    for (const field of entity.fields) {
      const raw = mapped.raw[field.key] ?? "";
      values[field.key] = null;
      if (!raw) {
        if (field.required) addError(field.key, `${field.label} é obrigatório.`);
        continue;
      }
      const result = parseField(field, raw);
      if (result.ok) values[field.key] = result.value;
      else addError(field.key, result.message);
    }

    if (rowIssues.length === 0) {
      const key = entity.keyFields.map((name) => String(values[name] ?? "")).join("|");
      const first = seen.get(key);
      if (first !== undefined) {
        addError(entity.keyFields[0], `Repetido: já aparece na linha ${first} (${key}).`);
      } else {
        seen.set(key, mapped.line);
      }
    }

    issues.push(...rowIssues);
    rows.push({ line: mapped.line, values, issues: rowIssues, ready: rowIssues.length === 0 });
  }

  const errorRows = rows.filter((row) => !row.ready).length;
  return {
    entity: entity.kind,
    totalRows: rows.length,
    readyRows: rows.length - errorRows,
    errorRows,
    rows,
    issues,
    errorCount: issues.filter((issue) => issue.severity === "erro").length,
    warningCount: issues.filter((issue) => issue.severity === "alerta").length,
    unmappedRequired: unmappedRequired(entity, mapping, defaults),
  };
}
