import ts from "/usr/local/slides_js/node_modules/typescript/lib/typescript.js";
import { readdir, readFile, writeFile } from "node:fs/promises";
import path from "node:path";

const root = process.cwd();
const ignore = new Set(["node_modules", ".git", "dist", ".output", "coverage"]);
const files = [];
async function walk(dir) {
  for (const entry of await readdir(dir, { withFileTypes: true })) {
    if (ignore.has(entry.name)) continue;
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) await walk(full);
    else if (/\.(ts|tsx)$/.test(entry.name)) files.push(full);
  }
}
await walk(root);
const diagnostics = [];
for (const file of files) {
  const text = await readFile(file, "utf8");
  const kind = file.endsWith(".tsx") ? ts.ScriptKind.TSX : ts.ScriptKind.TS;
  const sf = ts.createSourceFile(file, text, ts.ScriptTarget.Latest, true, kind);
  for (const diag of sf.parseDiagnostics) {
    const position =
      diag.start == null ? { line: 0, character: 0 } : sf.getLineAndCharacterOfPosition(diag.start);
    diagnostics.push({
      file: path.relative(root, file),
      line: position.line + 1,
      column: position.character + 1,
      code: diag.code,
      message: ts.flattenDiagnosticMessageText(diag.messageText, "\n"),
    });
  }
}
const report = { generatedAt: new Date().toISOString(), fileCount: files.length, diagnostics };
await writeFile("TS_SYNTAX_REPORT.json", JSON.stringify(report, null, 2) + "\n");
if (diagnostics.length) {
  for (const d of diagnostics)
    console.error(`${d.file}:${d.line}:${d.column} TS${d.code} ${d.message}`);
  process.exit(1);
}
console.log(`TypeScript syntax OK: ${files.length} files`);
