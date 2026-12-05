import { VARIAVEIS_MENSAGEM } from "./tipos-no";

const VAR_UMA_CHAVE = /(?<!\{)\{([a-z_]+)\}(?!\})/g;
const VAR_DUAS_CHAVES = /\{\{([a-z_]+)\}\}/g;

export const CHAVES_CONHECIDAS: ReadonlySet<string> = new Set([
  ...VARIAVEIS_MENSAGEM.map((v) => v.chave),
  "valor_com_desconto",
  "desconto",
  "data_suspensao",
  "meses",
]);

/** Variáveis usadas no texto, nos dois formatos: {nome} (editor) e {{nome}} (banco). */
export function variaveisDoTexto(texto: string): string[] {
  const achadas = new Set<string>();
  for (const m of texto.matchAll(VAR_DUAS_CHAVES)) achadas.add(m[1]);
  for (const m of texto.replace(VAR_DUAS_CHAVES, "").matchAll(VAR_UMA_CHAVE)) achadas.add(m[1]);
  return [...achadas];
}

export function variaveisDesconhecidas(texto: string): string[] {
  return variaveisDoTexto(texto).filter((v) => !CHAVES_CONHECIDAS.has(v));
}

/** O banco guarda {{nome}}; o editor mostra {nome}. */
export function paraFormatoBanco(texto: string): string {
  return texto.replace(VAR_UMA_CHAVE, "{{$1}}");
}
export function paraFormatoEditor(texto: string): string {
  return texto.replace(VAR_DUAS_CHAVES, "{$1}");
}

/** Prévia com valores de exemplo. Variável sem exemplo fica visível, entre chaves. */
export function previaDaMensagem(texto: string, exemplos?: Record<string, string>): string {
  const base: Record<string, string> = Object.fromEntries(
    VARIAVEIS_MENSAGEM.map((v) => [v.chave, v.exemplo]),
  );
  const valores = { ...base, ...exemplos };
  return paraFormatoEditor(texto).replace(
    /\{([a-z_]+)\}/g,
    (_, k: string) => valores[k] ?? `{${k}}`,
  );
}

/** WhatsApp: *negrito*, _itálico_ e ~riscado~ viram marcação de prévia. */
export type TrechoWhats = { texto: string; estilo?: "negrito" | "italico" | "riscado" };
export function trechosWhatsapp(texto: string): TrechoWhats[] {
  const saida: TrechoWhats[] = [];
  const re = /(\*[^*\n]+\*|_[^_\n]+_|~[^~\n]+~)/g;
  let ultimo = 0;
  for (const m of texto.matchAll(re)) {
    const i = m.index ?? 0;
    if (i > ultimo) saida.push({ texto: texto.slice(ultimo, i) });
    const bruto = m[0];
    const estilo = bruto[0] === "*" ? "negrito" : bruto[0] === "_" ? "italico" : "riscado";
    saida.push({ texto: bruto.slice(1, -1), estilo });
    ultimo = i + bruto.length;
  }
  if (ultimo < texto.length) saida.push({ texto: texto.slice(ultimo) });
  return saida;
}
