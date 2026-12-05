#!/usr/bin/env node
// Varredura de texto em inglês e jargão nas telas (src/pages, src/components/eva).
//
//   node scripts/qualidade/varredura-jargao.mjs             relatório (sai 0)
//   node scripts/qualidade/varredura-jargao.mjs --estrito   falha se achar fora da allowlist
//   node scripts/qualidade/varredura-jargao.mjs --json      saída em JSON
//
// Só olha o que o usuário lê: texto de JSX, atributos de tela (title, placeholder,
// aria-label, alt, label, description) e propriedades label/title/description/text/hint.
// Código, nomes de variável e comentários não contam. A allowlist
// (scripts/qualidade/jargao-allowlist.json) guarda "arquivo": [termos aceitos] e
// cresce só com justificativa; o objetivo é ela diminuir.

import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import ts from "typescript";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");
const ALLOWLIST_PATH = "scripts/qualidade/jargao-allowlist.json";
const SCAN_DIRS = ["src/pages", "src/components/eva"];

export const TERMOS = [
  { id: "not implemented", re: /not implemented/i, dica: 'use "Em breve" ou esconda a tela' },
  { id: "provider", re: /\bproviders?\b/i, dica: 'use "provedor" ou o nome do serviço' },
  { id: "canário", re: /\bcan[aá]rio\b/i, dica: 'use "teste controlado"' },
  { id: "runbook", re: /\brunbooks?\b/i, dica: 'use "passo a passo"' },
  { id: "postura", re: /\bpostura\b/i, dica: 'use "situação"' },
  { id: "COMPLETED", re: /\bCOMPLETED\b/, dica: 'use "Concluído"' },
  { id: "PAUSED", re: /\bPAUSED\b/, dica: 'use "Pausado"' },
  { id: "ACTIVE", re: /\bACTIVE\b/, dica: 'use "Ativo"' },
  { id: "RETIRED", re: /\bRETIRED\b/, dica: 'use "Aposentado"' },
  { id: "Auth", re: /\bAuth\b/, dica: 'use "Login" ou "Acesso"' },
  { id: "agent_key", re: /\bagent_key\b/, dica: "nome interno, não mostre" },
];

const ATRIBUTOS = new Set([
  "title",
  "placeholder",
  "aria-label",
  "alt",
  "label",
  "description",
  "hint",
  "tooltip",
]);
const PROPRIEDADES = new Set([
  "label",
  "title",
  "description",
  "text",
  "hint",
  "subtitle",
  "message",
  "emptyText",
]);

export function acharTermos(texto) {
  const t = texto.trim();
  if (t.length < 3) return [];
  return TERMOS.filter((x) => x.re.test(t)).map((x) => x.id);
}

export function varrerFonte(nomeArquivo, fonte) {
  const kind = nomeArquivo.endsWith(".tsx") ? ts.ScriptKind.TSX : ts.ScriptKind.TS;
  const sf = ts.createSourceFile(nomeArquivo, fonte, ts.ScriptTarget.Latest, true, kind);
  const achados = [];
  const registrar = (node, texto) => {
    for (const termo of acharTermos(texto)) {
      const { line } = sf.getLineAndCharacterOfPosition(node.getStart(sf));
      achados.push({
        arquivo: nomeArquivo,
        linha: line + 1,
        termo,
        trecho: texto.trim().slice(0, 80),
      });
    }
  };
  const visitar = (node) => {
    if (ts.isJsxText(node)) registrar(node, node.getText(sf));
    else if (ts.isJsxAttribute(node) && ATRIBUTOS.has(node.name.getText(sf))) {
      const init = node.initializer;
      if (init && ts.isStringLiteral(init)) registrar(init, init.text);
    } else if (
      ts.isPropertyAssignment(node) &&
      PROPRIEDADES.has(node.name.getText(sf).replace(/['"]/g, ""))
    ) {
      const v = node.initializer;
      if (ts.isStringLiteral(v) || ts.isNoSubstitutionTemplateLiteral(v)) registrar(v, v.text);
    }
    ts.forEachChild(node, visitar);
  };
  visitar(sf);
  return achados;
}

function listar(dir) {
  const abs = path.join(ROOT, dir);
  if (!fs.existsSync(abs)) return [];
  return fs
    .readdirSync(abs, { withFileTypes: true, recursive: true })
    .filter((e) => e.isFile() && /\.tsx?$/.test(e.name) && !/\.(test|spec)\.tsx?$/.test(e.name))
    .map((e) =>
      path.relative(ROOT, path.join(e.parentPath ?? e.path, e.name)).replaceAll("\\", "/"),
    );
}

export function varrerRepo() {
  return SCAN_DIRS.flatMap(listar).flatMap((f) =>
    varrerFonte(f, fs.readFileSync(path.join(ROOT, f), "utf8")),
  );
}

export function foraDaAllowlist(achados, allowlist) {
  return achados.filter((a) => !(allowlist[a.arquivo] ?? []).includes(a.termo));
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const args = new Set(process.argv.slice(2));
  const allowlistFile = path.join(ROOT, ALLOWLIST_PATH);
  const allowlist = fs.existsSync(allowlistFile)
    ? JSON.parse(fs.readFileSync(allowlistFile, "utf8"))
    : {};
  const todos = varrerRepo();
  const novos = foraDaAllowlist(todos, allowlist);
  if (args.has("--json")) console.log(JSON.stringify({ total: todos.length, novos }, null, 2));
  else {
    console.log(
      `Varredura de jargão: ${todos.length} ocorrência(s), ${novos.length} fora da allowlist.`,
    );
    const porTermo = {};
    for (const a of novos) porTermo[a.termo] = (porTermo[a.termo] ?? 0) + 1;
    for (const [t, n] of Object.entries(porTermo)) console.log(`  ${t}: ${n}`);
    for (const a of novos.slice(0, 60))
      console.log(`  ${a.arquivo}:${a.linha} [${a.termo}] ${a.trecho}`);
    if (novos.length > 60) console.log(`  ... e mais ${novos.length - 60} (use --json)`);
  }
  if (args.has("--estrito") && novos.length > 0) process.exit(1);
}
