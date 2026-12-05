/**
 * Leitura de CSV para a importação Celomar.
 *
 * Planilhas exportadas pelo Excel em português usam ponto e vírgula, porque a
 * vírgula é o separador decimal. O separador é detectado pelo cabeçalho.
 */

export type CsvDelimiter = ";" | "," | "\t";

export interface CsvTable {
  delimiter: CsvDelimiter;
  /** Cabeçalhos normalizados (ver `normalizeHeader`). */
  headers: string[];
  /** Cabeçalhos como vieram no arquivo, na mesma ordem. */
  rawHeaders: string[];
  /** Linhas de dados; `line` é o número da linha no arquivo (cabeçalho = 1). */
  rows: Array<{ line: number; values: Record<string, string> }>;
}

export class CsvParseError extends Error {
  constructor(
    message: string,
    readonly line: number,
  ) {
    super(message);
    this.name = "CsvParseError";
  }
}

export function normalizeHeader(value: string): string {
  return value
    .replace(/^\uFEFF/, "")
    .normalize("NFD")
    .replace(/[̀-ͯ]/g, "")
    .toLowerCase()
    .replace(/º|ª/g, "")
    .replace(/[^a-z0-9]+/g, "_")
    .replace(/^_+|_+$/g, "");
}

export function detectDelimiter(content: string): CsvDelimiter {
  const firstLine = content.replace(/^\uFEFF/, "").split(/\r?\n/, 1)[0] ?? "";
  const counts: Array<[CsvDelimiter, number]> = [
    [";", firstLine.split(";").length - 1],
    ["\t", firstLine.split("\t").length - 1],
    [",", firstLine.split(",").length - 1],
  ];
  const [best] = [...counts].sort((left, right) => right[1] - left[1]);
  return best && best[1] > 0 ? best[0] : ";";
}

interface RawRow {
  line: number;
  cells: string[];
}

function splitRecords(content: string, delimiter: CsvDelimiter): RawRow[] {
  const rows: RawRow[] = [];
  let row: string[] = [];
  let field = "";
  let quoted = false;
  let line = 1;
  let rowStartLine = 1;

  const pushRow = () => {
    row.push(field.trim());
    field = "";
    if (row.some((value) => value.length > 0)) rows.push({ line: rowStartLine, cells: row });
    row = [];
  };

  for (let index = 0; index < content.length; index += 1) {
    const character = content[index] ?? "";
    const next = content[index + 1] ?? "";

    if (character === '"') {
      if (quoted && next === '"') {
        field += '"';
        index += 1;
      } else {
        quoted = !quoted;
      }
      continue;
    }

    if (!quoted && character === delimiter) {
      row.push(field.trim());
      field = "";
      continue;
    }

    if (character === "\n" || character === "\r") {
      if (character === "\r" && next === "\n") index += 1;
      line += 1;
      if (quoted) {
        field += "\n";
        continue;
      }
      pushRow();
      rowStartLine = line;
      continue;
    }

    field += character;
  }

  if (quoted) throw new CsvParseError("Aspas abertas sem fechamento.", rowStartLine);
  if (field.length > 0 || row.length > 0) pushRow();
  return rows;
}

export function parseCsv(content: string): CsvTable {
  const clean = content.replace(/^\uFEFF/, "");
  const delimiter = detectDelimiter(clean);
  const records = splitRecords(clean, delimiter);
  const [header, ...data] = records;
  if (!header) throw new CsvParseError("Arquivo vazio.", 1);

  const rawHeaders = header.cells;
  const headers = rawHeaders.map(normalizeHeader);
  const seen = new Map<string, number>();
  headers.forEach((name, index) => {
    if (!name) return;
    if (seen.has(name)) {
      throw new CsvParseError(`Coluna repetida no cabeçalho: ${rawHeaders[index]}.`, header.line);
    }
    seen.set(name, index);
  });

  return {
    delimiter,
    headers,
    rawHeaders,
    rows: data.map((record) => ({
      line: record.line,
      values: Object.fromEntries(
        headers.map((name, index) => [name, record.cells[index] ?? ""] as const),
      ),
    })),
  };
}
