import { createHash } from "node:crypto";
import Papa from "papaparse";
import type { ZodType } from "zod";

export interface RowError {
  row: number;
  field?: string;
  message: string;
  raw: Record<string, unknown>;
}

export interface ValidationResult<T> {
  fileHash: string;
  totalRows: number;
  validRows: T[];
  errors: RowError[];
  duplicates: Array<{ key: string; rows: number[] }>;
}

export function validateCsv<T>(
  content: string,
  schema: ZodType<T>,
  duplicateKey: (row: T) => string | undefined,
): ValidationResult<T> {
  const parsed = Papa.parse<Record<string, unknown>>(content, {
    header: true,
    skipEmptyLines: "greedy",
    transformHeader: (header) => header.trim().toLowerCase(),
  });

  const validRows: T[] = [];
  const errors: RowError[] = [];
  const keys = new Map<string, number[]>();

  for (const parserError of parsed.errors) {
    errors.push({
      row: parserError.row ?? 0,
      message: parserError.message,
      raw: {},
    });
  }

  parsed.data.forEach((raw, index) => {
    const result = schema.safeParse(raw);
    if (!result.success) {
      for (const issue of result.error.issues) {
        errors.push({
          row: index + 2,
          field: issue.path.join("."),
          message: issue.message,
          raw,
        });
      }
      return;
    }
    validRows.push(result.data);
    const key = duplicateKey(result.data);
    if (key) keys.set(key, [...(keys.get(key) ?? []), index + 2]);
  });

  const duplicates = [...keys.entries()]
    .filter(([, rows]) => rows.length > 1)
    .map(([key, rows]) => ({ key, rows }));

  return {
    fileHash: createHash("sha256").update(content).digest("hex"),
    totalRows: parsed.data.length,
    validRows,
    errors,
    duplicates,
  };
}
