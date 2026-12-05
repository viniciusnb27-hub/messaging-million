import { existsSync, readFileSync } from "node:fs";

const required = [
  "AGENTS.md",
  "CODEX_START_HERE.md",
  "package.json",
  "apps/web/package.json",
  "packages/domain/src/index.ts",
  "packages/integrations/src/index.ts",
  "supabase/config.toml",
  "openapi/platform-api.yaml",
  "codex/taskboard.yaml",
];

const missing = required.filter((path) => !existsSync(path));
if (missing.length > 0) {
  console.error("Arquivos obrigatórios ausentes:", missing);
  process.exit(1);
}

const packageJson = JSON.parse(readFileSync("package.json", "utf8"));
if (!packageJson.packageManager?.startsWith("pnpm@")) {
  console.error("packageManager precisa fixar pnpm.");
  process.exit(1);
}

console.log(`Repositório válido. ${required.length} arquivos estruturais encontrados.`);
