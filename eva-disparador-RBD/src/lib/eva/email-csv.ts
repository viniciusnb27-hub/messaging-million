export type CsvContact = {
  email: string;
  name?: string;
  phone?: string;
  custom_vars: Record<string, string>;
};

export type CsvParseReport = {
  valid: CsvContact[];
  totalRows: number;
  invalid: { line: number; value: string }[];
  duplicates: number;
};

export type ImportBatchResult = {
  imported: number;
  duplicates: number;
  invalid: number;
  failedBatches: { batch: number; first: number; last: number }[];
};

export const IMPORT_BATCH_SIZE = 250;

const EMAIL_RE = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;
const RESERVED_KEYS = ["email", "e-mail", "nome", "name", "telefone", "phone"];

function rowToContact(row: Record<string, unknown>, email: string): CsvContact {
  const name = String(row.nome ?? row.name ?? "").trim();
  const phone = String(row.telefone ?? row.phone ?? "").trim();
  const customVars = Object.fromEntries(
    Object.entries(row)
      .filter(([key, value]) => !RESERVED_KEYS.includes(key.toLowerCase()) && value != null)
      .map(([key, value]) => [key.trim(), String(value).trim()])
      .filter(([key, value]) => key && value),
  );
  return { email, ...(name ? { name } : {}), ...(phone ? { phone } : {}), custom_vars: customVars };
}

/** Separa válidos, e-mails inválidos (com a linha do CSV) e duplicados dentro do arquivo. */
export function buildCsvReport(rows: Record<string, unknown>[]): CsvParseReport {
  const seen = new Set<string>();
  const report: CsvParseReport = { valid: [], totalRows: rows.length, invalid: [], duplicates: 0 };
  rows.forEach((row, index) => {
    const raw = String(row.email ?? row["e-mail"] ?? "")
      .trim()
      .toLowerCase();
    if (!raw || raw.length > 320 || !EMAIL_RE.test(raw)) {
      report.invalid.push({ line: index + 2, value: raw.slice(0, 120) });
      return;
    }
    if (seen.has(raw)) {
      report.duplicates += 1;
      return;
    }
    seen.add(raw);
    report.valid.push(rowToContact(row, raw));
  });
  return report;
}

export function chunkContacts<T>(items: T[], size = IMPORT_BATCH_SIZE): T[][] {
  const out: T[][] = [];
  for (let i = 0; i < items.length; i += size) out.push(items.slice(i, i + size));
  return out;
}

/** Envia lote a lote; falha em um lote não interrompe os demais. */
export async function importInBatches(
  contacts: CsvContact[],
  send: (
    batch: CsvContact[],
  ) => Promise<{ imported?: number; duplicates?: number; invalid?: number }>,
  onProgress?: (done: number, total: number) => void,
): Promise<ImportBatchResult> {
  const result: ImportBatchResult = { imported: 0, duplicates: 0, invalid: 0, failedBatches: [] };
  const batches = chunkContacts(contacts);
  for (let i = 0; i < batches.length; i += 1) {
    try {
      const r = await send(batches[i]);
      result.imported += r.imported ?? 0;
      result.duplicates += r.duplicates ?? 0;
      result.invalid += r.invalid ?? 0;
    } catch {
      result.failedBatches.push({
        batch: i + 1,
        first: i * IMPORT_BATCH_SIZE + 1,
        last: i * IMPORT_BATCH_SIZE + batches[i].length,
      });
    }
    onProgress?.(i + 1, batches.length);
  }
  return result;
}
