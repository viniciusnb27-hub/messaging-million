#!/usr/bin/env node
// Travas do padrão da Eva (docs/PADRAO-EVA.md).
//
// O legado fica numa baseline (scripts/padrao-eva-baseline.json): cada arquivo
// pode manter a contagem que tinha, mas não aumentar; arquivo novo nasce com
// zero. As regras de migration valem só para versões >= MIGRATION_RULES_FROM.
//
//   node scripts/padrao-eva-check.mjs              confere (CI)
//   node scripts/padrao-eva-check.mjs --atualizar  regrava a baseline (só para diminuir)
//
// Base para comparar (migration fora de ordem e baseline que cresceu):
// PR_BASE_SHA ou PADRAO_EVA_BASE (ref git). Sem base, essas duas checagens são puladas.

import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import ts from "typescript";

const DEFAULT_ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
export const BASELINE_PATH = "scripts/padrao-eva-baseline.json";
export const MIGRATION_RULES_FROM = "20261026300000";

const MIGRATIONS_DIR = "supabase/migrations";
export const MIGRATION_VERSION_MAP =
  "docs/operations/migrations-mapa-versoes-prod-repo-20261105.json";
const SCREENS_DIR = "src/pages";
const V11_DIR = "src/pages/v11/";
const TOKEN_CSS = new Set(["src/styles.css"]);
const SKIP_FILES = new Set(["src/routeTree.gen.ts"]);

// Textos que não vão para a tela (seção "Textos" do padrão).
export const FORBIDDEN_TEXT = [
  { pattern: /\bC[\s-]?Level\b/, hint: 'use "Diretoria"' },
  { pattern: /\blorem ipsum\b/i, hint: "texto de exemplo" },
  { pattern: /\bcoming soon\b/i, hint: 'use "Em breve"' },
];

const PALETTE =
  "slate|gray|zinc|neutral|stone|red|orange|amber|yellow|lime|green|emerald|teal|cyan|sky|blue|indigo|violet|purple|fuchsia|pink|rose";
const UTILITY =
  "bg|text|border|border-[trblxy]|ring|ring-offset|fill|stroke|from|via|to|outline|shadow|divide|placeholder|accent|caret|decoration";
const COLOR_PATTERNS = [
  // Classe Tailwind da paleta crua (bg-red-500, text-white) em vez do token (bg-destructive).
  new RegExp(`(?<![\\w-])(?:${UTILITY})-(?:(?:${PALETTE})-\\d{2,3}|white|black)(?![\\w-])`, "g"),
  // Hex: 6/8 dígitos, ou 3/4 com ao menos uma letra (evita "PR #605").
  /(?<![\w&])#(?:[0-9a-fA-F]{8}|[0-9a-fA-F]{6}|(?=[0-9a-fA-F]{0,3}[a-fA-F])[0-9a-fA-F]{3,4})(?![\w-])/g,
  // Funções de cor com valor literal; hsl(var(--token)) é token e passa.
  /\b(?:rgba?|hsla?|oklch|oklab|hwb)\(\s*(?!var\()/g,
];

// Estilo inline de cor (style={{ color/background... }}): a cor vem de token, não de valor solto.
// Valor com var(--token) passa; qualquer outro valor conta.
const INLINE_COLOR_PROPS = new Set([
  "color",
  "background",
  "backgroundColor",
  "borderColor",
  "boxShadow",
  "fill",
  "stroke",
]);

function countInlineColorStyles(node, sf) {
  if (!ts.isJsxAttribute(node) || node.name.getText(sf) !== "style") return 0;
  const expression =
    node.initializer && ts.isJsxExpression(node.initializer) ? node.initializer.expression : null;
  if (!expression || !ts.isObjectLiteralExpression(expression)) return 0;
  let count = 0;
  for (const property of expression.properties) {
    if (!ts.isPropertyAssignment(property) || !INLINE_COLOR_PROPS.has(property.name.getText(sf)))
      continue;
    const value = property.initializer;
    const text = ts.isStringLiteralLike(value)
      ? value.text
      : ts.isTemplateExpression(value)
        ? value.getText(sf)
        : "";
    if (!text.includes("var(")) count += 1;
  }
  return count;
}

// Palavras inglesas que não entram em texto de tela (use o equivalente em português).
// Só vale para o que o usuário vê: texto JSX, rótulos/acessibilidade e toast.
export const ENGLISH_UI_WORDS = [
  "loading",
  "error",
  "save",
  "cancel",
  "delete",
  "submit",
  "search",
  "settings",
  "dashboard",
  "lead",
  "leads",
  "checkout",
  "please",
  "failed",
  "success",
  "click",
  "close",
  "edit",
  "remove",
  "confirm",
  "welcome",
  "password",
  "sign in",
  "log in",
  "logout",
  "sign out",
  "no data",
  "not found",
  "try again",
  "upload",
  "download",
  "enable",
  "disable",
  "back",
  "next",
  "warning",
  "invalid",
  "required",
  "retry",
  "create",
  "update",
];
const ENGLISH_UI = new RegExp(
  `(?<![\\p{L}\\d_-])(?:${ENGLISH_UI_WORDS.join("|")})(?![\\p{L}\\d_-])`,
  "iu",
);
const UI_ATTRIBUTES = new Set([
  "placeholder",
  "title",
  "aria-label",
  "alt",
  "label",
  "description",
  "helperText",
  "emptyText",
]);

export function isEnglishUiText(text) {
  const clean = text.trim();
  if (clean.length < 3 || /[À-ÿ]/.test(clean)) return false; // acento = português
  if (/[{}=;<>]/.test(clean)) return false; // código, não texto
  return ENGLISH_UI.test(clean);
}

const LOG_SECRET =
  /console\.(?:log|info|warn|error|debug)\([^\n]*(?:Deno\.env|process\.env|token|secret|senha|password|api[_-]?key|authorization|service_role|bearer)/gi;

function run(root, args) {
  return execFileSync("git", args, {
    cwd: root,
    encoding: "utf8",
    stdio: ["ignore", "pipe", "pipe"],
  });
}

function listFiles(root) {
  // Arquivos versionados + novos ainda não versionados (o CI vê os dois).
  const out = run(root, ["ls-files", "-z", "--cached", "--others", "--exclude-standard"]);
  return out
    .split("\0")
    .filter(Boolean)
    .filter((file) => fs.existsSync(path.join(root, file)))
    .sort();
}

function countMatches(text, regexes) {
  let total = 0;
  for (const regex of regexes) {
    const flags = regex.flags.includes("g") ? regex.flags : `${regex.flags}g`;
    total += (text.match(new RegExp(regex.source, flags)) ?? []).length;
  }
  return total;
}

function hasMessageProperty(node) {
  if (
    (ts.isPropertyAssignment(node) || ts.isShorthandPropertyAssignment(node)) &&
    node.name.text === "message"
  ) {
    return true;
  }
  return ts.forEachChild(node, hasMessageProperty) === true;
}

// Uma passada de AST por arquivo: `any` explícito, cor solta e texto proibido em literais.
export function scanTypeScript(file, source) {
  const kind = file.endsWith(".tsx") ? ts.ScriptKind.TSX : ts.ScriptKind.TS;
  const sf = ts.createSourceFile(file, source, ts.ScriptTarget.Latest, false, kind);
  let anyCount = 0;
  let logSemMensagem = 0;
  const usesFailureLogger = source.includes("failureLogger(");
  let estiloInline = 0;
  const texts = [];
  const uiTexts = [];
  const visit = (node) => {
    if (node.kind === ts.SyntaxKind.AnyKeyword) anyCount += 1;
    estiloInline += countInlineColorStyles(node, sf);
    if (
      ts.isStringLiteral(node) ||
      ts.isNoSubstitutionTemplateLiteral(node) ||
      ts.isTemplateHead(node) ||
      ts.isTemplateMiddle(node) ||
      ts.isTemplateTail(node)
    ) {
      texts.push(node.text);
    } else if (ts.isJsxText(node)) {
      texts.push(node.getText(sf));
    }
    if (ts.isJsxText(node)) uiTexts.push(node.getText(sf));
    // Log de falha das Edges: precisa de `message` em português (ver _shared/failure-log.ts).
    if (
      ts.isCallExpression(node) &&
      (node.expression.getText(sf) === "logFailure" ||
        (usesFailureLogger && node.expression.getText(sf) === "fail")) &&
      !node.arguments.some((arg) => hasMessageProperty(arg))
    ) {
      logSemMensagem += 1;
    }
    if (
      ts.isJsxAttribute(node) &&
      UI_ATTRIBUTES.has(node.name.getText(sf)) &&
      node.initializer &&
      ts.isStringLiteral(node.initializer)
    ) {
      uiTexts.push(node.initializer.text);
    }
    if (ts.isCallExpression(node) && /^toast(\.\w+)?$/.test(node.expression.getText(sf))) {
      const first = node.arguments[0];
      if (first && (ts.isStringLiteral(first) || ts.isNoSubstitutionTemplateLiteral(first))) {
        uiTexts.push(first.text);
      }
    }
    ts.forEachChild(node, visit);
  };
  visit(sf);
  const joined = texts.join("\n");
  return {
    textoIngles: uiTexts.filter(isEnglishUiText).length,
    any: anyCount,
    logSemMensagem,
    estiloInline,
    corSolta: countMatches(joined, COLOR_PATTERNS),
    textoProibido: countMatches(
      joined,
      FORBIDDEN_TEXT.map((rule) => rule.pattern),
    ),
  };
}

export function collectCounts(root, files) {
  const counts = {
    any: {},
    corSolta: {},
    estiloInline: {},
    textoProibido: {},
    textoIngles: {},
    segredoEmLog: {},
    logSemMensagem: {},
  };
  const put = (rule, file, value) => {
    if (value > 0) counts[rule][file] = value;
  };
  for (const file of files) {
    if (SKIP_FILES.has(file) || file.endsWith(".d.ts")) continue;
    const isTs = /\.(ts|tsx)$/.test(file);
    const inSrc = file.startsWith("src/");
    const inEdge = file.startsWith("supabase/functions/");
    const inWorkers = file.startsWith("workers/");
    if (isTs && (inSrc || inEdge || inWorkers)) {
      const source = fs.readFileSync(path.join(root, file), "utf8");
      const result = scanTypeScript(file, source);
      put("any", file, result.any);
      if (inSrc) {
        put("corSolta", file, result.corSolta);
        put("estiloInline", file, result.estiloInline);
        put("textoProibido", file, result.textoProibido);
        put("textoIngles", file, result.textoIngles);
      }
      if (inEdge) {
        put("segredoEmLog", file, countMatches(source, [LOG_SECRET]));
        if (!file.endsWith("_shared/failure-log.ts"))
          put("logSemMensagem", file, result.logSemMensagem);
      }
    } else if (inSrc && file.endsWith(".css") && !TOKEN_CSS.has(file)) {
      const source = fs.readFileSync(path.join(root, file), "utf8");
      put("corSolta", file, countMatches(source, COLOR_PATTERNS.slice(1)));
    }
  }
  return counts;
}

export function legacyScreens(files) {
  return files.filter(
    (file) =>
      file.startsWith(`${SCREENS_DIR}/`) &&
      !file.startsWith(V11_DIR) &&
      /\.(tsx|ts|css)$/.test(file),
  );
}

// ---------- migrations ----------

const MIGRATION_NAME = /^(\d{14})_[a-z0-9_]+\.sql$/;

function stripSqlComments(sql) {
  return sql.replace(/--[^\n]*/g, "").replace(/\/\*[\s\S]*?\*\//g, "");
}

function normalizeName(name) {
  const clean = name.replace(/"/g, "").toLowerCase();
  return clean.includes(".") ? clean : `public.${clean}`;
}

function stripDollarBodies(sql) {
  return sql.replace(/\$(\w*)\$[\s\S]*?\$\1\$/g, "");
}

// Casa "schema.nome" com ou sem aspas; em public o schema é opcional.
function sqlNamePattern(name) {
  const [schema, object] = name.split(".");
  const schemaPart = `"?${schema}"?\\.`;
  return `${schema === "public" ? `(?:${schemaPart})?` : schemaPart}"?${object}"?`;
}

// Comandos que apagam dado (início do statement). `before truncate` em trigger e
// `revoke truncate` são proteções, não apagam nada. Regras vindas do #598.
const DESTRUCTIVE_SQL = [
  /^drop table\b/i,
  /^drop schema\b/i,
  /^truncate\b(?! (?:table )?pg_temp\.)/i,
  /^alter table\b[^;]*\bdrop (?:column\b|(?!constraint|policy|trigger|default|not\b|identity\b)[a-z_"])/i,
];

// A regra de migration destrutiva vale só para o trem 47 em diante (o legado não é reescrito).
export const DESTRUCTIVE_RULES_FROM = "20261031230000";
function destructiveRulesApply(file) {
  const version = /(\d{14})_[^/\\]*$/.exec(file)?.[1];
  return !version || version >= DESTRUCTIVE_RULES_FROM;
}

export function checkMigrationSql(file, sql) {
  const problems = [];
  const code = stripSqlComments(sql);
  const comments = (sql.match(/--[^\n]*/g) ?? []).join("\n").toLowerCase();
  const allowAnon = /padrao-eva:\s*definer-anon\s+\S/.test(comments);
  const allowName = /padrao-eva:\s*nome-livre\s+\S/.test(comments);

  // Funções: nome eva_* e DEFINER só com justificativa + GRANT restrito.
  const fnRegex =
    /create\s+(?:or\s+replace\s+)?function\s+((?:"?[\w]+"?\.)?"?[\w]+"?)\s*\(([\s\S]*?)(?=\bcreate\s+(?:or\s+replace\s+)?function\b|$)/gi;
  for (const match of code.matchAll(fnRegex)) {
    const name = normalizeName(match[1]);
    const shortName = name.split(".").pop();
    const body = match[2];
    if (!allowName && !shortName.startsWith("eva_")) {
      problems.push(`${file}: função ${name} fora do padrão de nome eva_<domínio>_<ação>`);
    }
    // O corpo entre $$ não conta: "security definer" vale só no cabeçalho/rodapé.
    if (!/\bsecurity\s+definer\b/i.test(stripDollarBodies(body))) continue;
    const nameRe = sqlNamePattern(name);
    const revoke = new RegExp(
      `revoke\\s+(?:all|execute)(?:\\s+privileges)?\\s+on\\s+function\\s+${nameRe}\\b[\\s\\S]*?\\bfrom\\b[^;]*\\bpublic\\b`,
      "i",
    );
    if (!revoke.test(code)) {
      problems.push(
        `${file}: ${name} é SECURITY DEFINER sem "revoke all on function ... from public"`,
      );
    }
    const openGrant = new RegExp(
      `grant\\s+(?:all|execute)(?:\\s+privileges)?\\s+on\\s+function\\s+${nameRe}\\b[^;]*\\bto\\b[^;]*\\b(public|anon)\\b`,
      "i",
    );
    if (openGrant.test(code) && !allowAnon) {
      problems.push(
        `${file}: ${name} é SECURITY DEFINER com GRANT para public/anon (use "-- padrao-eva: definer-anon <motivo>" se for intencional)`,
      );
    }
    if (!/definer[^\n]*justific|justific[^\n]*definer/.test(comments)) {
      problems.push(
        `${file}: ${name} é SECURITY DEFINER sem comentário "-- SECURITY DEFINER (justificativa): ..."`,
      );
    }
  }

  // Tabelas novas: RLS ligada; em public, com policy.
  const tableRegex = /create\s+table\s+(?:if\s+not\s+exists\s+)?((?:"?[\w]+"?\.)?"?[\w]+"?)/gi;
  for (const match of code.matchAll(tableRegex)) {
    const name = normalizeName(match[1]);
    const nameRe = sqlNamePattern(name);
    const rls = new RegExp(
      `alter\\s+table\\s+(?:if\\s+exists\\s+)?(?:only\\s+)?${nameRe}\\s+enable\\s+row\\s+level\\s+security`,
      "i",
    );
    if (!rls.test(code)) problems.push(`${file}: tabela ${name} sem "enable row level security"`);
    const policy = new RegExp(`create\\s+policy\\s+[\\s\\S]*?\\bon\\s+${nameRe}\\b`, "i");
    if (name.startsWith("public.") && !policy.test(code)) {
      problems.push(`${file}: tabela ${name} sem policy (create policy ... on ${name})`);
    }
  }

  // Produção é só forward-fix: migration não apaga dado nem desliga RLS.
  // Recriar função, policy, trigger ou view continua permitido (correção compensatória).
  const allowDestructive = /padrao-eva:\s*destrutiva\s+\S/.test(comments);
  for (const statement of stripDollarBodies(code).split(";")) {
    const text = statement.trim().replace(/\s+/g, " ");
    if (!text) continue;
    if (!destructiveRulesApply(file)) continue;
    if (DESTRUCTIVE_SQL.some((re) => re.test(text)) && !allowDestructive) {
      problems.push(
        `${file}: comando destrutivo "${text.slice(0, 70)}" (migration só aditiva; se for intencional, "-- padrao-eva: destrutiva <motivo>" e revisão humana)`,
      );
    }
    if (/^alter table\b[^;]*\bdisable row level security\b/i.test(text)) {
      problems.push(`${file}: "${text.slice(0, 70)}" desliga RLS (tabela exposta sem RLS)`);
    }
  }

  // Flags: nome eva.<domínio>_<função> e dono registrado.
  if (/eva_feature_flag_defaults/i.test(code)) {
    for (const flag of code.matchAll(/'(eva\.[^']*)'/g)) {
      if (!/^eva\.[a-z0-9]+(?:_[a-z0-9]+)+$/.test(flag[1])) {
        problems.push(`${file}: flag '${flag[1]}' fora do padrão eva.<domínio>_<funcao>`);
      }
    }
    if (!/--\s*dono:/.test(comments)) {
      problems.push(`${file}: flag nova sem linha "-- dono: <quem liga e desliga>"`);
    }
  }
  return problems;
}

// Delimitador de dólar quebrado ($$ que virou $): tag com contagem ímpar ou "$" solto fora de string.
// Vale para migration >= DESTRUCTIVE_RULES_FROM e para teste pgTAP alterado no PR.
export function checkDollarQuoting(file, sql) {
  const problems = [];
  const counts = {};
  for (const tag of sql.match(/\$[A-Za-z_]*\$/g) ?? []) counts[tag] = (counts[tag] ?? 0) + 1;
  for (const [tag, n] of Object.entries(counts)) {
    if (n % 2) problems.push(`${file}: delimitador ${tag} aparece ${n}x (ímpar): $$ quebrado?`);
  }
  const lone = sql
    .split("\n")
    .map((line, i) => [
      i + 1,
      line
        .replace(/'[^']*'/g, "")
        .replace(/\$[A-Za-z_]*\$/g, "")
        .replace(/--.*$/, ""),
    ])
    .filter(([, line]) => /\$(?![0-9A-Za-z_{])/.test(line))
    .map(([n]) => n);
  if (lone.length) {
    problems.push(
      `${file}: "$" solto fora de string na(s) linha(s) ${lone.slice(0, 6).join(", ")}`,
    );
  }
  return problems;
}

// Migration antiga que só trocou de nome para a versão que produção já registrou não é migration
// nova: produção não a recusa, porque já tem essa versão. Vale só para o que está no mapa como
// renomeado, com o nome antigo no main e o mesmo conteúdo. Depois do merge o arquivo já está no
// main e esta exceção não se aplica mais a ele.
export function reconciledRenames(root, baseSet) {
  const mapPath = path.join(root, MIGRATION_VERSION_MAP);
  if (!fs.existsSync(mapPath)) return new Set();
  const renames = new Set();
  for (const par of JSON.parse(fs.readFileSync(mapPath, "utf8")).pares ?? []) {
    if (par.status !== "renomeado") continue;
    const file = `${MIGRATIONS_DIR}/${par.arquivoDepois}`;
    const fullPath = path.join(root, file);
    if (!par.arquivoDepois.startsWith(`${par.versaoProd}_`)) continue;
    if (!baseSet.has(`${MIGRATIONS_DIR}/${par.arquivoAntes}`) || !fs.existsSync(fullPath)) continue;
    const sha256 = createHash("sha256").update(fs.readFileSync(fullPath)).digest("hex");
    if (sha256 === par.sha256Arquivo) renames.add(file);
  }
  return renames;
}

export function checkMigrations(root, files, baseFiles, changedTests = []) {
  const problems = [];
  const migrations = files.filter(
    (file) => file.startsWith(`${MIGRATIONS_DIR}/`) && file.endsWith(".sql"),
  );
  const seen = new Map();
  for (const file of migrations) {
    const base = path.basename(file);
    const match = MIGRATION_NAME.exec(base);
    const version = /^(\d{14})/.exec(base)?.[1];
    if (version && version >= MIGRATION_RULES_FROM) {
      if (!match)
        problems.push(`${file}: nome fora do padrão <14 dígitos>_<nome_em_minusculas>.sql`);
      problems.push(...checkMigrationSql(file, fs.readFileSync(path.join(root, file), "utf8")));
    }
    if (version && version >= DESTRUCTIVE_RULES_FROM) {
      problems.push(...checkDollarQuoting(file, fs.readFileSync(path.join(root, file), "utf8")));
    }
    if (version) {
      if (seen.has(version))
        problems.push(`${file}: versão ${version} repetida (${seen.get(version)})`);
      seen.set(version, file);
    }
  }
  if (baseFiles) {
    const baseMigrations = baseFiles.filter(
      (file) => file.startsWith(`${MIGRATIONS_DIR}/`) && file.endsWith(".sql"),
    );
    const baseSet = new Set(baseMigrations);
    const maxBase = baseMigrations
      .map((file) => /^(\d{14})/.exec(path.basename(file))?.[1])
      .filter(Boolean)
      .sort()
      .pop();
    const renames = reconciledRenames(root, baseSet);
    for (const file of migrations) {
      if (baseSet.has(file) || renames.has(file)) continue;
      const version = /^(\d{14})/.exec(path.basename(file))?.[1];
      if (!version) problems.push(`${file}: migration nova sem versão de 14 dígitos`);
      else if (maxBase && version <= maxBase) {
        problems.push(
          `${file}: migration fora de ordem (${version} <= ${maxBase}, a maior do main); produção recusa`,
        );
      }
    }
  }
  for (const file of changedTests) {
    if (!file.endsWith(".sql") || !fs.existsSync(path.join(root, file))) continue;
    problems.push(...checkDollarQuoting(file, fs.readFileSync(path.join(root, file), "utf8")));
  }
  return problems;
}

// ---------- baseline ----------

export function buildBaseline(root, files) {
  return {
    descricao:
      "Legado fora do padrão (docs/PADRAO-EVA.md). Só pode diminuir. Regerar: node scripts/padrao-eva-check.mjs --atualizar",
    telasLegado: legacyScreens(files),
    contagens: collectCounts(root, files),
  };
}

function totals(baseline) {
  const result = { telasLegado: baseline.telasLegado?.length ?? 0 };
  for (const [rule, perFile] of Object.entries(baseline.contagens ?? {})) {
    result[rule] = Object.values(perFile).reduce((sum, value) => sum + value, 0);
  }
  return result;
}

export function compareWithBaseline(current, baseline) {
  const problems = [];
  const allowedScreens = new Set(baseline.telasLegado ?? []);
  for (const file of current.telasLegado) {
    if (!allowedScreens.has(file)) {
      problems.push(`${file}: tela nova fora de src/pages/v11 (telas novas só na v11)`);
    }
  }
  const labels = {
    any: "`any` explícito novo (use unknown + Zod ou tipo explícito)",
    corSolta: "cor solta nova (use os tokens de src/styles.css: bg-primary, text-destructive, ...)",
    estiloInline:
      "cor em style={{ ... }} (use classes de token: bg-primary, eva-tone-*, eva-status-*; style só com var(--token))",
    textoProibido: "texto proibido na tela (ex.: C-Level → Diretoria)",
    textoIngles: "texto de tela em inglês (tudo que o usuário vê é português do Brasil)",
    logSemMensagem:
      "log de falha sem message em português (passe message: o que houve, por quê e o que fazer)",
    segredoEmLog: "log de Edge Function com cara de segredo (token, env, authorization)",
  };
  for (const [rule, perFile] of Object.entries(current.contagens)) {
    const allowed = baseline.contagens?.[rule] ?? {};
    for (const [file, count] of Object.entries(perFile)) {
      const limit = allowed[file] ?? 0;
      if (count > limit) problems.push(`${file}: ${labels[rule]} — ${count} (baseline ${limit})`);
    }
  }
  return problems;
}

export function baselineGrowth(baseline, baseBaseline) {
  const now = totals(baseline);
  const before = totals(baseBaseline);
  return (
    Object.keys(now)
      // Regra nova (ausente na baseline da base) entra com o legado dela; só vale daí em diante.
      .filter((key) => key in before && now[key] > before[key])
      .map(
        (key) =>
          `${BASELINE_PATH}: total de "${key}" cresceu (${before[key] ?? 0} → ${now[key]}); a baseline só diminui`,
      )
  );
}

function resolveBase(root) {
  const ref = process.env.PR_BASE_SHA || process.env.PADRAO_EVA_BASE;
  if (!ref) return null;
  try {
    run(root, ["rev-parse", "--verify", `${ref}^{commit}`]);
    return ref;
  } catch {
    console.warn(`padrao-eva: base ${ref} não encontrada; checagens contra o main puladas.`);
    return null;
  }
}

export function main({ root = DEFAULT_ROOT, argv = process.argv.slice(2) } = {}) {
  const files = listFiles(root);
  const current = buildBaseline(root, files);
  const baselineFile = path.join(root, BASELINE_PATH);

  if (argv.includes("--atualizar")) {
    fs.writeFileSync(baselineFile, `${JSON.stringify(current, null, 2)}\n`);
    console.log(`padrao-eva: baseline regravada (${JSON.stringify(totals(current))}).`);
    return 0;
  }

  const baseline = JSON.parse(fs.readFileSync(baselineFile, "utf8"));
  const base = resolveBase(root);
  const baseFiles = base
    ? run(root, ["ls-tree", "-r", "--name-only", base]).split("\n").filter(Boolean)
    : null;

  // pgTAP alterado no PR (contra a base): confere o delimitador de dólar.
  let changedTests = [];
  if (base) {
    try {
      changedTests = run(root, ["diff", "--name-only", base, "--", "supabase/tests/database"])
        .split("\n")
        .filter(Boolean);
    } catch {
      // base sem histórico local: sem lista de testes alterados
    }
  }

  const problems = [
    ...compareWithBaseline(current, baseline),
    ...checkMigrations(root, files, baseFiles, changedTests),
  ];
  if (base) {
    try {
      const baseBaseline = JSON.parse(run(root, ["show", `${base}:${BASELINE_PATH}`]));
      problems.push(...baselineGrowth(baseline, baseBaseline));
    } catch {
      // Base sem baseline (primeiro PR das travas): nada a comparar.
    }
  }

  if (problems.length) {
    console.error(
      `padrao-eva: ${problems.length} problema(s) fora do padrão (docs/PADRAO-EVA.md):`,
    );
    for (const problem of problems) console.error(`  - ${problem}`);
    return 1;
  }
  const now = totals(current);
  const allowed = totals(baseline);
  const shrunk = Object.keys(allowed).filter((key) => (now[key] ?? 0) < allowed[key]);
  console.log(`padrao-eva: ok. Legado: ${JSON.stringify(now)}.`);
  if (shrunk.length) {
    console.log(
      `padrao-eva: o legado diminuiu em ${shrunk.join(", ")}; rode --atualizar para travar o ganho.`,
    );
  }
  return 0;
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.exitCode = main();
}
