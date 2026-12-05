// Partes puras do job mensal da Receita (receita-atualizar-job.mjs): sem rede, sem banco, sem disco.

export const TABELAS = ["municipios", "empresas", "simples", "estabelecimentos"];

const GB = 1024 ** 3;

/** Pasta do mês mais recente (YYYY-MM) numa resposta PROPFIND do WebDAV da Receita. */
export function ultimoMes(xml) {
  const meses = [
    ...new Set([...String(xml).matchAll(/\/webdav\/(\d{4}-\d{2})\//g)].map((m) => m[1])),
  ].sort();
  return meses.length ? meses[meses.length - 1] : null;
}

/** ZIPs (nome + tamanho) de uma pasta mensal, numa resposta PROPFIND. */
export function listarZips(xml) {
  const itens = [];
  for (const bloco of String(xml).matchAll(/<d:response>([\s\S]*?)<\/d:response>/g)) {
    const href = /<d:href>([\s\S]*?)<\/d:href>/.exec(bloco[1])?.[1];
    const bytes = /<d:getcontentlength>(\d+)<\/d:getcontentlength>/.exec(bloco[1])?.[1];
    if (!href || !bytes || !/\.zip$/i.test(href)) continue;
    const nome = decodeURIComponent(href.split("/").pop());
    if (/^[A-Za-z0-9_.-]+$/.test(nome)) itens.push({ nome, bytes: Number(bytes) });
  }
  return itens.sort((a, b) => a.nome.localeCompare(b.nome));
}

/** Tabela de destino de um arquivo da Receita, ou null se não é uma das quatro que atualizamos. */
export function classificarArquivo(nome) {
  const n = String(nome).toLowerCase();
  if (/^estabelecimentos\d*\.zip$/.test(n)) return "estabelecimentos";
  if (/^empresas\d*\.zip$/.test(n)) return "empresas";
  if (/^simples(\.zip|\d+\.zip)$/.test(n)) return "simples";
  if (/^municipios\.zip$/.test(n)) return "municipios";
  return null;
}

/** Arquivos que o job carrega, na ordem das TABELAS (pequenas primeiro). */
export function selecionarArquivos(zips) {
  return zips
    .map((z) => ({ ...z, tabela: classificarArquivo(z.nome) }))
    .filter((z) => z.tabela)
    .sort(
      (a, b) =>
        TABELAS.indexOf(a.tabela) - TABELAS.indexOf(b.tabela) ||
        a.nome.localeCompare(b.nome, "en", { numeric: true }),
    );
}

/**
 * Espaço em disco: a carga cria cópias novas das quatro tabelas (≈ tamanho atual, com índices), mais
 * o maior ZIP no disco, mais o CSV do maior ZIP dentro de raw_* (≈ 8x o ZIP), mais uma reserva.
 */
export function avaliarDisco({
  livreBytes,
  tabelasAtuaisBytes,
  maiorZipBytes,
  reservaBytes = 15 * GB,
}) {
  const necessario = tabelasAtuaisBytes + maiorZipBytes + maiorZipBytes * 8 + reservaBytes;
  const ok = livreBytes >= necessario;
  return { ok, necessario, livreBytes, motivo: ok ? null : "disco_insuficiente" };
}

/** Piso para continuar durante a carga: abaixo disso aborta antes de encher o disco. */
export function discoSuficienteParaArquivo({ livreBytes, zipBytes, reservaBytes = 10 * GB }) {
  return livreBytes >= zipBytes * 9 + reservaBytes;
}

/**
 * Valida a carga nova antes de trocar. Linhas e ativos não podem cair abaixo da razão mínima
 * (Receita só cresce; queda grande = arquivo cortado ou colunas deslocadas).
 */
export function validarContagens({ novo, atual, minimoRazao = 0.9, minimoAtivosRazao = 0.85 }) {
  const falhas = [];
  for (const tabela of TABELAS) {
    const n = novo[tabela] ?? 0;
    const a = atual[tabela] ?? 0;
    if (!(n > 0)) falhas.push(`${tabela}: vazia`);
    else if (a > 0 && n < a * minimoRazao)
      falhas.push(`${tabela}: ${n} < ${Math.floor(a * minimoRazao)}`);
  }
  const na = novo.ativos ?? 0;
  const aa = atual.ativos ?? 0;
  if (aa > 0 && na < aa * minimoAtivosRazao)
    falhas.push(`ativos: ${na} < ${Math.floor(aa * minimoAtivosRazao)}`);
  return { ok: falhas.length === 0, falhas };
}

/** Prefixos de 2 dígitos do CNPJ: 100 lotes de registrar_saidas. */
export function prefixosLote() {
  return Array.from({ length: 100 }, (_, i) => String(i).padStart(2, "0"));
}

/** Mês só aceito no formato YYYY-MM (vai para caminho de URL e SQL). */
export function mesValido(mes) {
  return /^\d{4}-(0[1-9]|1[0-2])$/.test(String(mes));
}
