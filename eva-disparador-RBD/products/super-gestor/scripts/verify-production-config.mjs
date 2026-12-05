import { readFile } from "node:fs/promises";
import { resolve } from "node:path";

const file = process.argv[2] ?? "config/production-readiness.json";
let config;
try {
  config = JSON.parse(await readFile(resolve(file), "utf8"));
} catch (error) {
  console.error(`Não foi possível ler ${file}:`, error instanceof Error ? error.message : error);
  process.exit(1);
}

const missing = [];
function walk(value, path = "config") {
  if (value === null || value === "" || value === undefined) missing.push(path);
  else if (Array.isArray(value) && value.length === 0) missing.push(path);
  else if (typeof value === "object" && !Array.isArray(value)) {
    for (const [key, child] of Object.entries(value)) walk(child, `${path}.${key}`);
  }
}
walk(config);

if (config.approved !== true) missing.push("config.approved");
if (Object.values(config.providers ?? {}).some((provider) => provider?.sandboxApproved !== true)) {
  missing.push("config.providers.*.sandboxApproved");
}
if (Object.values(config.legal ?? {}).some((approved) => approved !== true)) {
  missing.push("config.legal.*");
}

if (missing.length > 0) {
  console.error("Produção bloqueada. Itens pendentes:");
  for (const item of [...new Set(missing)].sort()) console.error(`- ${item}`);
  process.exit(2);
}

console.log("Configuração de produção completa. Ainda execute QA e canário.");
