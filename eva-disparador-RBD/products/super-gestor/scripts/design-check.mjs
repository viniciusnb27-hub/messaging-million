import { readFile, writeFile } from "node:fs/promises";
import { existsSync } from "node:fs";
import path from "node:path";

const root = process.cwd();
const releaseTarget = process.env.RELEASE_TARGET ?? "pilot";
const sourcePath = path.join(root, "design-system/eva-source.json");
const failures = [];
const warnings = [];
if (!existsSync(sourcePath)) failures.push("design-system/eva-source.json ausente.");
let source = {};
if (existsSync(sourcePath)) source = JSON.parse(await readFile(sourcePath, "utf8"));
if (source.exact_snapshot !== true) {
  const message = "Design exato da EVA ainda não foi sincronizado.";
  if (releaseTarget === "production") failures.push(message);
  else warnings.push(message);
}
if (source.exact_snapshot === true && !source.sourceCommit)
  failures.push("Snapshot exato sem commit de origem.");
if (source.sourceDirty === true)
  failures.push("O clone da EVA estava modificado durante a sincronização.");
if (!existsSync(path.join(root, "packages/yatta-ui/src/eva")))
  failures.push("Pacote EVA do design system ausente.");
const report = {
  ok: failures.length === 0,
  releaseTarget,
  source,
  failures,
  warnings,
  checkedAt: new Date().toISOString(),
};
await writeFile(
  path.join(root, "validation/design-check.json"),
  JSON.stringify(report, null, 2) + "\n",
);
console.log(JSON.stringify(report, null, 2));
if (!report.ok) process.exit(1);
