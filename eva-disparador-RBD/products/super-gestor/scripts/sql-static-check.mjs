import { readdir, readFile, writeFile } from "node:fs/promises";
import path from "node:path";

const dir = path.resolve("supabase/migrations");
const files = (await readdir(dir)).filter((name) => name.endsWith(".sql")).sort();
const diagnostics = [];

function stripSql(text) {
  return text
    .replace(/--.*$/gm, "")
    .replace(/\/\*[\s\S]*?\*\//g, "")
    .replace(/\$\$[\s\S]*?\$\$/g, "$$BODY$$")
    .replace(/'(?:''|[^'])*'/g, "''");
}

for (const name of files) {
  const text = await readFile(path.join(dir, name), "utf8");
  const clean = stripSql(text);
  let depth = 0;
  for (const character of clean) {
    if (character === "(") depth += 1;
    if (character === ")") depth -= 1;
    if (depth < 0) break;
  }
  if (depth !== 0) diagnostics.push({ file: name, message: `parentheses depth ${depth}` });
  if (!/\b(begin|create|alter|insert|do)\b/i.test(clean)) {
    diagnostics.push({ file: name, message: "no SQL statement detected" });
  }
  if (!clean.trim().endsWith(";")) {
    diagnostics.push({ file: name, message: "file does not end in semicolon" });
  }
}

const report = { generatedAt: new Date().toISOString(), fileCount: files.length, diagnostics };
await writeFile("SQL_STATIC_REPORT.json", JSON.stringify(report, null, 2) + "\n");
for (const item of diagnostics) console.error(`${item.file}: ${item.message}`);
if (diagnostics.length) process.exit(1);
console.log(`SQL static check OK: ${files.length} migrations`);
