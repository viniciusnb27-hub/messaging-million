#!/usr/bin/env node
// Gera o texto "O que mudou" do Manual a partir dos PRs mesclados no período.
//
//   node scripts/qualidade/manual-o-que-mudou.mjs [--desde 7.days] [--ate HEAD] [--saida arquivo.md]
//
// Sem --saida, escreve na tela. Não edita o Manual sozinho: quem publica copia o texto
// (ou aponta --saida para um capítulo). Só lê o git; não chama rede.

import { execFileSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const SEP_CAMPO = "\x1f";
const SEP_REG = "\x1e";

// "Trem 24 (eva_trem_24_20261026): incorpora x (#885)" → { trem: "24", texto: "incorpora x" }.
export function limparTitulo(titulo) {
  let texto = titulo.trim();
  let trem = null;
  const m = texto.match(/^Trem\s+(\d+[a-z]?)\s*\([^)]*\):\s*(.*)$/i);
  if (m) {
    trem = m[1];
    texto = m[2];
  }
  texto = texto
    .replace(/^(Telas|Noite|Fix|Feat):\s*/i, "")
    .replace(/\s*\(#\d+\)\s*$/, "")
    .trim();
  return { trem, texto };
}

export function lerCommits(registros) {
  const itens = [];
  for (const reg of registros.split(SEP_REG)) {
    const [hash, data, assunto, corpo = ""] = reg.trim().split(SEP_CAMPO);
    if (!hash) continue;
    const pr = (assunto.match(/#(\d+)/) ?? corpo.match(/#(\d+)/) ?? [])[1] ?? null;
    const primeiraLinhaCorpo =
      corpo
        .split("\n")
        .map((l) => l.trim())
        .find(Boolean) ?? "";
    const ehMergeDePr = /^Merge (pull request|branch|remote-tracking)/i.test(assunto);
    const titulo = ehMergeDePr ? primeiraLinhaCorpo : assunto;
    if (!titulo || /^Merge /i.test(titulo)) continue;
    const { trem, texto } = limparTitulo(titulo);
    if (!texto) continue;
    itens.push({ hash: hash.slice(0, 8), data, pr, trem, texto });
  }
  return itens;
}

export function montarMarkdown(itens, { desde, ate }) {
  const linhas = [
    `# O que mudou`,
    "",
    `Período: ${desde} até ${ate}. Gerado a partir dos PRs mesclados; revise antes de publicar.`,
    "",
  ];
  if (itens.length === 0) {
    linhas.push("Nenhuma mudança registrada no período.");
    return linhas.join("\n") + "\n";
  }
  const vistos = new Set();
  const porTrem = new Map();
  for (const it of itens) {
    const chave = `${it.pr ?? it.hash}`;
    if (vistos.has(chave)) continue;
    vistos.add(chave);
    const grupo = it.trem ? `Trem ${it.trem}` : "Fora de trem";
    if (!porTrem.has(grupo)) porTrem.set(grupo, []);
    porTrem.get(grupo).push(it);
  }
  for (const [grupo, lista] of porTrem) {
    linhas.push(`## ${grupo}`, "");
    for (const it of lista)
      linhas.push(`- ${it.texto}${it.pr ? ` (PR ${it.pr})` : ""} — ${it.data}`);
    linhas.push("");
  }
  return linhas.join("\n");
}

function git(args) {
  return execFileSync("git", args, { encoding: "utf8", maxBuffer: 32 * 1024 * 1024 });
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const a = process.argv.slice(2);
  const opt = (nome, padrao) => (a.includes(nome) ? a[a.indexOf(nome) + 1] : padrao);
  const desde = opt("--desde", "7.days");
  const ate = opt("--ate", "HEAD");
  const saida = opt("--saida", null);
  const bruto = git([
    "log",
    ate,
    `--since=${desde}`,
    "--first-parent",
    `--format=%H${SEP_CAMPO}%cs${SEP_CAMPO}%s${SEP_CAMPO}%b${SEP_REG}`,
  ]);
  const md = montarMarkdown(lerCommits(bruto), { desde, ate });
  if (saida) fs.writeFileSync(saida, md);
  else process.stdout.write(md);
}
