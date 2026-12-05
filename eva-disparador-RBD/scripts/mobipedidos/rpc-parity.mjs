#!/usr/bin/env node
// Paridade entre o SPA e as migrations do MobiPedidos (repo pedidosfreemobi) e o schema pedidos da EVA.
// Só lê arquivos. tests/unit/mobipedidos-parity.test.ts usa este módulo.
//
//   node scripts/mobipedidos/rpc-parity.mjs --mp <repo-mp>       atualiza mp-usage.json
//   node scripts/mobipedidos/rpc-parity.mjs --surface <arquivo>  escreve a superfície que o MP guarda
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const HERE = path.dirname(fileURLToPath(import.meta.url));
export const USAGE_FILE = path.join(HERE, "mp-usage.json");
const EVA_MIGRATIONS = path.resolve(HERE, "../../supabase/migrations");

// Só sai do comentário de linha: dentro das funções não há "--" em literal de texto.
const stripComments = (sql) => sql.replace(/--.*$/gm, "");

function closingParen(text, open) {
  let depth = 0;
  for (let index = open; index < text.length; index += 1) {
    if (text[index] === "(") depth += 1;
    if (text[index] === ")") {
      depth -= 1;
      if (depth === 0) return index;
    }
  }
  return -1;
}

function splitTopLevel(text) {
  const parts = [];
  let depth = 0;
  let current = "";
  for (const char of text) {
    if (char === "(" || char === "[") depth += 1;
    if (char === ")" || char === "]") depth -= 1;
    if (char === "," && depth === 0) {
      parts.push(current);
      current = "";
    } else {
      current += char;
    }
  }
  if (current.trim()) parts.push(current);
  return parts;
}

const normalizeType = (type) =>
  type
    .trim()
    .toLowerCase()
    .replace(/\s+/g, " ")
    .replace(/^(public|pedidos)\./, "");

function parseArgs(text) {
  return splitTopLevel(text).map((raw) => {
    const [head, ...defaults] = raw.trim().split(/\s+(?:default\b|=)\s*/i);
    const match = /^(p_\w+)\s+(.+)$/s.exec(head.trim());
    return {
      name: match ? match[1] : null,
      type: normalizeType(match ? match[2] : head),
      optional: defaults.length > 0,
    };
  });
}

/** Estado final das funções de `schema`, aplicando as migrations em ordem. */
export function functionsFromMigrations(sqlFiles, schema) {
  const surface = new Map();
  const statement = new RegExp(
    `\\b(create(?:\\s+or\\s+replace)?\\s+function|alter\\s+function|drop\\s+function(?:\\s+if\\s+exists)?|grant\\s+execute\\s+on\\s+function|revoke\\s+(?:all|execute)(?:\\s+privileges)?\\s+on\\s+function)\\s+${schema}\\.(\\w+)\\s*\\(`,
    "gi",
  );
  for (const raw of sqlFiles) {
    const sql = stripComments(raw);
    for (const match of sql.matchAll(statement)) {
      const verb = match[1].toLowerCase().replace(/\s+/g, " ");
      const name = match[2];
      const open = match.index + match[0].length - 1;
      const close = closingParen(sql, open);
      if (close < 0) continue;
      const tail = sql.slice(close + 1, close + 400);
      if (verb.startsWith("create")) {
        const previous = surface.get(name);
        surface.set(name, {
          args: parseArgs(sql.slice(open + 1, close)),
          grants: new Set(verb.includes("replace") && previous ? previous.grants : []),
        });
      } else if (verb.startsWith("drop")) {
        surface.delete(name);
      } else if (verb.startsWith("alter")) {
        if (/^\s*set\s+schema\b/i.test(tail)) surface.delete(name);
      } else if (surface.has(name)) {
        const roles = (/^\s*(?:to|from)\s+([^;]+);/i.exec(tail)?.[1] ?? "")
          .split(",")
          .map((role) => role.trim());
        for (const role of roles) {
          if (verb.startsWith("grant")) surface.get(name).grants.add(role);
          else surface.get(name).grants.delete(role);
        }
      }
    }
  }
  return surface;
}

function readMigrations(directory) {
  return fs
    .readdirSync(directory)
    .filter((file) => file.endsWith(".sql"))
    .sort()
    .map((file) => fs.readFileSync(path.join(directory, file), "utf8"));
}

export function evaSurface(directory = EVA_MIGRATIONS) {
  const files = readMigrations(directory).filter((sql) => /\bpedidos\./.test(sql));
  return functionsFromMigrations(files, "pedidos");
}

function closingBrace(text, open) {
  let depth = 0;
  for (let index = open; index < text.length; index += 1) {
    if (text[index] === "{") depth += 1;
    if (text[index] === "}") {
      depth -= 1;
      if (depth === 0) return index;
    }
  }
  return -1;
}

/** RPCs citadas no código do SPA, com os parâmetros passados em objeto literal. */
export function usageFromSource(sources) {
  const usage = new Map();
  for (const source of sources) {
    for (const match of source.matchAll(/["'`](mobipedidos_[a-z0-9_]+)["'`]\s*(,\s*\{)?/g)) {
      const params = usage.get(match[1]) ?? new Set();
      if (match[2]) {
        const open = match.index + match[0].length - 1;
        const body = source.slice(open, closingBrace(source, open) + 1);
        for (const param of body.matchAll(/\b(p_\w+)\s*[:,}]/g)) params.add(param[1]);
      }
      usage.set(match[1], params);
    }
  }
  return usage;
}

function sourceFiles(directory) {
  return fs.readdirSync(directory, { withFileTypes: true }).flatMap((entry) => {
    const full = path.join(directory, entry.name);
    if (entry.isDirectory()) return entry.name === "test" ? [] : sourceFiles(full);
    return /\.tsx?$/.test(entry.name) && !/\.test\.tsx?$/.test(entry.name) ? [full] : [];
  });
}

/** O que o MP espera da EVA: chamadas do SPA e funções das migrations do MP. */
export function mpUsage(repo) {
  const usage = usageFromSource(
    sourceFiles(path.join(repo, "src")).map((file) => fs.readFileSync(file, "utf8")),
  );
  const migrations = functionsFromMigrations(
    readMigrations(path.join(repo, "supabase/migrations")),
    "public",
  );
  const sorted = (entries) =>
    Object.fromEntries([...entries].sort(([a], [b]) => a.localeCompare(b)));
  return {
    rpcs: sorted([...usage].map(([name, params]) => [name, [...params].sort()])),
    functions: sorted(
      [...migrations]
        .filter(([name]) => name.startsWith("mobipedidos_"))
        .map(([name, fn]) => [name, fn.args.map((arg) => arg.type)]),
    ),
  };
}

/** Lista as divergências. Vazio = o SPA e as migrations do MP cabem na EVA. */
export function compare(usage, surface, { absentOnPurpose = {}, serverOnly = {} } = {}) {
  const problems = [];
  for (const [name, params] of Object.entries(usage.rpcs)) {
    const fn = surface.get(name);
    if (!fn) {
      problems.push(`${name}: o SPA chama e a EVA não tem`);
      continue;
    }
    if (!(name in serverOnly) && !fn.grants.has("authenticated")) {
      problems.push(`${name}: sem GRANT para authenticated`);
    }
    const known = new Set(fn.args.map((arg) => arg.name));
    for (const param of params) {
      if (!known.has(param)) problems.push(`${name}: a EVA não tem o parâmetro ${param}`);
    }
    for (const arg of fn.args) {
      if (params.length && !arg.optional && !params.includes(arg.name)) {
        problems.push(`${name}: o SPA não passa ${arg.name}, obrigatório na EVA`);
      }
    }
  }
  for (const [name, types] of Object.entries(usage.functions)) {
    if (name in absentOnPurpose) continue;
    const fn = surface.get(name);
    if (!fn) {
      problems.push(`${name}: existe nas migrations do MP e não na EVA`);
    } else if (fn.args.map((arg) => arg.type).join() !== types.join()) {
      problems.push(
        `${name}: assinatura diferente (MP ${types.join(", ")}; EVA ${fn.args.map((arg) => arg.type).join(", ")})`,
      );
    }
  }
  return problems.sort();
}

export function surfaceJson(surface) {
  const entries = [...surface].sort(([a], [b]) => a.localeCompare(b));
  return Object.fromEntries(
    entries.map(([name, fn]) => [
      name,
      {
        args: fn.args.map((arg) => ({ name: arg.name, optional: arg.optional })),
        grants: [...fn.grants].sort(),
      },
    ]),
  );
}

function main(argv) {
  const value = (flag) => (argv.includes(flag) ? argv[argv.indexOf(flag) + 1] : null);
  const mp = value("--mp");
  const out = value("--surface");
  if (!mp && !out) {
    console.error("uso: rpc-parity.mjs --mp <repo-mp> | --surface <arquivo.json>");
    return 2;
  }
  if (mp) fs.writeFileSync(USAGE_FILE, `${JSON.stringify(mpUsage(mp), null, 2)}\n`);
  if (out) fs.writeFileSync(out, `${JSON.stringify(surfaceJson(evaSurface()), null, 2)}\n`);
  return 0;
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.exitCode = main(process.argv.slice(2));
}
