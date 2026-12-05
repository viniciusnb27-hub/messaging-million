#!/usr/bin/env node
// Porte automático de migration do MobiPedidos (repo pedidosfreemobi) para o schema pedidos da EVA.
// Converte nomes e aponta o que precisa de decisão humana. Não aplica nada em banco nenhum.
// Uso: node scripts/mobipedidos/port-mp-migration.mjs <migration-do-mp.sql> [--out <arquivo.sql>]
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

// Na EVA o usuário do restaurante é o perfil EVA: comparar membership com auth.uid() erra
// quando o login central tem outro id.
const RENAMES = [
  [/\(select auth\.uid\(\)\)/g, "(select pedidos_private.current_user_id())"],
  [/\bauth\.uid\(\)/g, "pedidos_private.current_user_id()"],
  [/\bpublic\.(?!eva_)/g, "pedidos."],
  [/\binternal\./g, "pedidos_private."],
  [/\bset schema internal\b/g, "set schema pedidos_private"],
  [/\bset schema public\b/g, "set schema pedidos"],
];

const WARNINGS = [
  {
    code: "plan_limit_local",
    pattern: /mobipedidos_plan_limit_reached/,
    message: "o limite do plano é da EVA (gatilho mobipedidos_orders_plan_limit): não espelhar",
  },
  {
    code: "secret_in_table",
    pattern: /\bmobipedidos_secrets\b/,
    message: "segredo fica no Vault, nunca em tabela",
  },
  {
    code: "function_owned_by_eva",
    pattern:
      /function\s+(?:public|internal)\.mobipedidos_(?:persist_order|create_order|transition_order)\b/,
    message: "a EVA tem versão mais nova (Pix, Open Delivery, canais): refazer em cima dela",
  },
  {
    code: "new_table",
    pattern: /create table/i,
    message:
      "tabela nova precisa de RLS, policy e índice em toda FK (pedidos_security_catalog, pedidos_pii_scope)",
  },
];

export function portSql(sql) {
  const warnings = WARNINGS.filter((rule) => rule.pattern.test(sql)).map(({ code, message }) => ({
    code,
    message,
  }));
  let ported = sql;
  for (const [pattern, replacement] of RENAMES) ported = ported.replace(pattern, replacement);
  return { sql: ported, warnings };
}

function main(argv) {
  const outIndex = argv.indexOf("--out");
  const out = outIndex >= 0 ? argv[outIndex + 1] : null;
  const source = argv.find((arg, index) => !arg.startsWith("--") && index !== outIndex + 1);
  if (!source || (outIndex >= 0 && !out)) {
    console.error("uso: port-mp-migration.mjs <migration-do-mp.sql> [--out <arquivo.sql>]");
    return 2;
  }
  const { sql, warnings } = portSql(fs.readFileSync(source, "utf8"));
  const banner = `-- Porte de ${path.basename(source)} (pedidosfreemobi) por scripts/mobipedidos/port-mp-migration.mjs.\n`;
  if (out) fs.writeFileSync(out, banner + sql);
  else process.stdout.write(banner + sql);
  for (const warning of warnings) console.error(`AVISO ${warning.code}: ${warning.message}`);
  return 0;
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.exitCode = main(process.argv.slice(2));
}
