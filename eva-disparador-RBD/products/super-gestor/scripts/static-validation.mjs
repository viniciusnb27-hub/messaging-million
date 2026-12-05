import { readFile, readdir, stat, writeFile } from "node:fs/promises";
import { existsSync } from "node:fs";
import path from "node:path";
import { spawnSync } from "node:child_process";

const root = process.cwd();
const ignored = new Set(["node_modules", ".git", "dist", ".output", "coverage"]);
const files = [];

async function walk(dir) {
  for (const entry of await readdir(dir, { withFileTypes: true })) {
    if (ignored.has(entry.name)) continue;
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) await walk(full);
    else files.push(full);
  }
}
await walk(root);

const checks = [];
const jsonErrors = [];
for (const file of files.filter((file) => file.endsWith(".json"))) {
  try {
    JSON.parse(await readFile(file, "utf8"));
  } catch (error) {
    jsonErrors.push(`${path.relative(root, file)}: ${error}`);
  }
}
checks.push({ name: "json", ok: jsonErrors.length === 0, details: jsonErrors });

const shellErrors = [];
for (const file of files.filter((file) => file.endsWith(".sh"))) {
  const result = spawnSync("bash", ["-n", file], { encoding: "utf8" });
  if (result.status !== 0) shellErrors.push(`${path.relative(root, file)}: ${result.stderr}`);
}
checks.push({ name: "bash-syntax", ok: shellErrors.length === 0, details: shellErrors });

const secretPatterns = [
  /-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----/,
  /sk-[A-Za-z0-9_-]{20,}/,
  // Atribuição com valor de verdade, conferida linha a linha. Não contam como
  // segredo: valor vazio, o valor local padrão, comparação (==), referência a
  // variável ou comando ("${X}", "$X", "$(cmd)") e marcadores de exemplo
  // ("...", "<chave>"), como os de docs/29_FLOW_AMBIENTES.md e
  // scripts/supabase-seed-celomar.sh.
  /SUPABASE_SERVICE_ROLE_KEY[ \t]*=(?!=)[ \t]*(?!local-service-role-key|["'`]?(?:\$[{(A-Za-z_]|\.\.\.|<)|["'`]{0,2}[ \t]*$)\S/m,
];
const secretHits = [];
for (const file of files) {
  if (/\.(jpg|jpeg|png|zip|pdf|webp)$/i.test(file)) continue;
  let content;
  try {
    content = await readFile(file, "utf8");
  } catch {
    continue;
  }
  for (const pattern of secretPatterns) {
    if (pattern.test(content)) secretHits.push(path.relative(root, file));
  }
}
checks.push({ name: "secrets", ok: secretHits.length === 0, details: [...new Set(secretHits)] });

const report = {
  generatedAt: new Date().toISOString(),
  ok: checks.every((check) => check.ok),
  fileCount: files.length,
  checks,
};
await writeFile("STATIC_VALIDATION_REPORT.json", JSON.stringify(report, null, 2) + "\n");
for (const check of checks) console.log(`${check.ok ? "OK" : "FAIL"} ${check.name}`);
if (!report.ok) process.exit(1);
