/**
 * Leitura do CSV enviado. O modelo pede "CSV UTF-8", mas o Excel em português
 * também salva "CSV (separado por vírgulas)" em Windows-1252 (ANSI). Lido
 * como UTF-8, esse arquivo troca os acentos por "�". Nesse caso o arquivo é
 * lido de novo como Windows-1252 e quem enviou recebe um aviso.
 */
export interface CsvFileContent {
  content: string;
  /** Aviso para mostrar ao lado do nome do arquivo. */
  notice?: string;
}

const REPLACEMENT_CHAR = String.fromCharCode(0xfffd);

export async function readCsvFile(file: Blob): Promise<CsvFileContent> {
  const bytes = await file.arrayBuffer();
  const utf8 = new TextDecoder("utf-8").decode(bytes);
  if (!utf8.includes(REPLACEMENT_CHAR)) return { content: utf8 };
  try {
    return {
      content: new TextDecoder("windows-1252").decode(bytes),
      notice:
        "Arquivo salvo fora do padrão UTF-8 (provavelmente ANSI). Foi lido como Windows-1252; confira os acentos. Se puder, salve de novo como CSV UTF-8.",
    };
  } catch {
    return {
      content: utf8,
      notice:
        "Alguns acentos não puderam ser lidos. Salve o arquivo de novo como CSV UTF-8 e envie outra vez.",
    };
  }
}
