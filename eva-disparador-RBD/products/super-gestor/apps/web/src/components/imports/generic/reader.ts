import { parseCsv, type CsvTable } from "../celomar/csv";

export interface ReadableFile {
  name: string;
  arrayBuffer(): Promise<ArrayBuffer>;
  text(): Promise<string>;
}

/** O que o leitor precisa da biblioteca de planilhas (SheetJS), injetada para não pesar o pacote do app. */
export interface XlsxLib {
  read(
    data: Uint8Array,
    options: { type: "array" },
  ): {
    SheetNames: string[];
    Sheets: Record<string, unknown>;
  };
  utils: { sheet_to_csv(sheet: unknown, options: { FS: string; blankrows: boolean }): string };
}

export interface ReadTableOptions {
  /** Carrega a biblioteca XLSX sob demanda; sem ela só CSV é aceito. */
  loadXlsx?: () => Promise<XlsxLib>;
}

const isSpreadsheet = (name: string) => /\.xlsx?$/i.test(name);

/** Lê CSV (texto) ou planilha XLSX/XLS (primeira aba) e devolve a tabela do importador. */
export async function readTable(
  file: ReadableFile,
  options: ReadTableOptions = {},
): Promise<CsvTable> {
  if (!isSpreadsheet(file.name)) return parseCsv(await file.text());
  if (!options.loadXlsx) {
    throw new Error("Leitura de XLSX não habilitada neste ambiente. Exporte a planilha como CSV.");
  }
  const xlsx = await options.loadXlsx();
  const book = xlsx.read(new Uint8Array(await file.arrayBuffer()), { type: "array" });
  const sheet = book.Sheets[book.SheetNames[0] ?? ""];
  if (!sheet) throw new Error("A planilha não tem nenhuma aba.");
  return parseCsv(xlsx.utils.sheet_to_csv(sheet, { FS: ";", blankrows: false }));
}
