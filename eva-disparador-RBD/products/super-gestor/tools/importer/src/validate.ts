import { createHash } from "node:crypto";
import { parseDelimited, rowsToObjects } from "./csv.js";
import { importSchemas, type ImportType } from "./schemas.js";

export interface ImportValidationRow {
  rowNumber: number;
  status: "VALID" | "INVALID";
  normalized?: Record<string, unknown>;
  errors: string[];
}

export interface ImportValidationReport {
  importType: ImportType;
  sha256: string;
  totalRows: number;
  validRows: number;
  invalidRows: number;
  rows: ImportValidationRow[];
}

export function validateImport(importType: ImportType, content: string): ImportValidationReport {
  const objects = rowsToObjects(parseDelimited(content));
  const schema = importSchemas[importType];
  const rows = objects.map<ImportValidationRow>((row, index) => {
    const result = schema.safeParse(row);
    if (result.success) {
      return {
        rowNumber: index + 2,
        status: "VALID",
        normalized: result.data,
        errors: [],
      };
    }
    return {
      rowNumber: index + 2,
      status: "INVALID",
      errors: result.error.issues.map(
        (issue) => `${issue.path.join(".") || "row"}: ${issue.message}`,
      ),
    };
  });

  return {
    importType,
    sha256: createHash("sha256").update(content).digest("hex"),
    totalRows: rows.length,
    validRows: rows.filter((row) => row.status === "VALID").length,
    invalidRows: rows.filter((row) => row.status === "INVALID").length,
    rows,
  };
}
